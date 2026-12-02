import AppKit

@MainActor
final class AppState {
    static let shared = AppState()
    weak var main: MainWindowController?
    var detached: [DetachedWindowController] = []
    let panels = PanelManager()

    /// Handles a dropped tab or panel. `side` splits the pane; otherwise the
    /// item goes into the pane at `index`.
    func drop(_ pb: NSPasteboard, into pane: PaneViewController, index: Int?, side: SplitSide?) -> Bool {
        var tab: SessionTab?
        if let s = pb.string(forType: .leylineTab), let id = UUID(uuidString: s) {
            tab = TabRegistry.tab(id)
        } else if let s = pb.string(forType: .leylinePanel), let kind = PanelKind(rawValue: s) {
            tab = panels.makeTab(kind)
        }
        guard let tab, let area = pane.area else { return false }
        if let side {
            area.split(tab, side: side, of: pane)
        } else {
            pane.insert(tab, at: index)
            area.activePane = pane
        }
        pane.view.window?.makeKeyAndOrderFront(nil)
        return true
    }

    func moveToNewWindow(_ tab: SessionTab, at screenPoint: NSPoint?) {
        // A window that already holds only this tab stays as it is.
        if let wc = tab.window?.windowController as? DetachedWindowController, wc.area.allTabs.count == 1 {
            if let screenPoint { wc.window?.setFrameTopLeftPoint(screenPoint) }
            return
        }
        let wc = DetachedWindowController(tab: tab, at: screenPoint)
        detached.append(wc)
        wc.showWindow(nil)
    }

    func moveToMainWindow(_ tab: SessionTab) {
        guard let main else { return }
        main.area.open(tab)
        main.window?.makeKeyAndOrderFront(nil)
    }

    /// Opens a session or document, or brings an existing tab forward.
    func open(_ content: TabContent, beside: Bool = false, newWindow: Bool = false) {
        if let existing = TabRegistry.existing(content), let pane = existing.pane {
            if newWindow {
                moveToNewWindow(existing, at: nil)
            } else {
                pane.select(existing)
                pane.area?.activePane = pane
                existing.window?.makeKeyAndOrderFront(nil)
            }
            return
        }
        let tab = SessionTab(content)
        if newWindow {
            let wc = DetachedWindowController(tab: tab, at: nil)
            detached.append(wc)
            wc.showWindow(nil)
            return
        }
        guard let main else { return }
        main.area.open(tab, beside: beside)
        main.window?.makeKeyAndOrderFront(nil)
    }

    /// Selecting a space or location shows its overview. One overview tab is
    /// reused, so moving through the tree does not pile up tabs.
    func openOverview(spaceID: String, locationID: String?) {
        let content = TabContent.overview(spaceID: spaceID, locationID: locationID)
        if TabRegistry.existing(content) != nil { open(content); return }
        if let old = TabRegistry.tabs.first(where: { if case .overview = $0.content { return true }; return false }),
           let pane = old.pane, let i = pane.tabs.firstIndex(of: old) {
            pane.insert(SessionTab(content), at: i)
            pane.close(old)
            pane.area?.activePane = pane
            return
        }
        open(content)
    }

    func openSession(_ r: Resource, access: Access? = nil, beside: Bool = false, newWindow: Bool = false) {
        guard let a = access ?? r.defaultAccess else { return }
        if a.proto == .winbox {
            showExternalProgramNotice(r)
            return
        }
        guard a.proto.opensAsTab else { return }
        open(.session(resourceID: r.id, accessID: a.id), beside: beside, newWindow: newWindow)
    }

    func showExternalProgramNotice(_ r: Resource) {
        let alert = NSAlert()
        alert.messageText = Lf("WinBox opens in its own window for %@.", r.name)
        alert.informativeText = L("Leyline checks the route and peer first, and passes no password. The router's identity is not confirmed. This mock-up starts no program.")
        alert.addButton(withTitle: L("OK"))
        if let w = main?.window { alert.beginSheetModal(for: w) } else { alert.runModal() }
    }
}

// MARK: - Shared window behaviour

/// A window with a session area. Tab commands from the menu bar arrive here.
@MainActor
class SessionWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let area = SessionAreaViewController()

    var activePane: PaneViewController? { area.activePane }
    var selectedTab: SessionTab? { area.selectedTab }

    @objc func closeTab(_ sender: Any?) {
        if let tab = selectedTab { tab.pane?.close(tab) } else { window?.performClose(sender) }
    }

    @objc func closeWindow(_ sender: Any?) { window?.performClose(sender) }

    @objc func selectNextTab(_ sender: Any?) { activePane?.selectNext(1) }
    @objc func selectPreviousTab(_ sender: Any?) { activePane?.selectNext(-1) }

    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        guard let pane = activePane, !pane.tabs.isEmpty else { return }
        let i = sender.tag == 9 ? pane.tabs.count - 1 : sender.tag - 1
        if i < pane.tabs.count { pane.select(pane.tabs[i]) }
    }

    @objc func focusNextPane(_ sender: Any?) {
        guard let next = area.otherPane(than: activePane) else { return }
        area.activePane = next
        if let v = next.selected?.viewController.view { window?.makeFirstResponder(firstKeyView(in: v) ?? v) }
    }

    @objc func splitRight(_ sender: Any?) {
        guard let tab = selectedTab, let pane = tab.pane else { return }
        area.split(tab, side: .trailing, of: pane)
    }

    @objc func moveTabToOtherSide(_ sender: Any?) {
        guard let tab = selectedTab, let other = area.otherPane(than: tab.pane) else { return }
        other.insert(tab)
        area.activePane = other
    }

    @objc func moveTabToNewWindow(_ sender: Any?) {
        if let tab = selectedTab { AppState.shared.moveToNewWindow(tab, at: nil) }
    }

    @objc func moveTabToMainWindow(_ sender: Any?) {
        if let tab = selectedTab { AppState.shared.moveToMainWindow(tab) }
    }

    @objc func askClaudeForHelp(_ sender: Any?) {
        guard let r = selectedTab?.resource ?? AppState.shared.main?.sidebar.selectedResource else { return }
        AppState.shared.main?.askClaude(for: r, from: selectedTab)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)):
            return (activePane?.tabs.count ?? 0) > 1
        case #selector(selectTabByNumber(_:)):
            return (activePane?.tabs.count ?? 0) >= (item.tag == 9 ? 1 : item.tag)
        case #selector(splitRight(_:)):
            guard let tab = selectedTab, let pane = tab.pane else { return false }
            return area.canSplit(tab, from: pane)
        case #selector(moveTabToOtherSide(_:)), #selector(focusNextPane(_:)):
            return selectedTab != nil && area.panes.count > 1
        case #selector(moveTabToNewWindow(_:)):
            return selectedTab != nil
        case #selector(moveTabToMainWindow(_:)):
            return selectedTab != nil && self !== AppState.shared.main
        case #selector(askClaudeForHelp(_:)):
            return (selectedTab?.resource ?? AppState.shared.main?.sidebar.selectedResource) != nil
        default:
            return true
        }
    }

    func firstKeyView(in v: NSView) -> NSView? {
        if v.canBecomeKeyView { return v }
        for s in v.subviews { if let f = firstKeyView(in: s) { return f } }
        return nil
    }
}

// MARK: - A separate window for tabs

@MainActor
final class DetachedWindowController: SessionWindowController {
    init(tab: SessionTab, at screenPoint: NSPoint?) {
        let size = tab.window?.frame.size ?? NSSize(width: 900, height: 620)
        let w = NSWindow(
            contentRect: NSRect(origin: .zero, size: NSSize(width: max(640, size.width * 0.7), height: max(460, size.height * 0.8))),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.collectionBehavior.insert(.fullScreenPrimary)
        w.minSize = NSSize(width: 480, height: 360)
        super.init(window: w)
        w.delegate = self
        w.contentViewController = area
        area.onEmpty = { [weak self] in self?.window?.close() }
        area.onSelectionChange = { [weak self] tab in self?.update(tab) }
        area.panes[0].insert(tab)
        if let p = screenPoint {
            w.setFrameTopLeftPoint(NSPoint(x: p.x - 40, y: p.y + 14))
        } else {
            w.cascadeTopLeft(from: NSPoint(x: (AppState.shared.main?.window?.frame.minX ?? 100) + 60, y: (AppState.shared.main?.window?.frame.maxY ?? 800) - 60))
        }
        update(tab)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func update(_ tab: SessionTab?) {
        window?.title = tab?.title ?? L("Sessions")
        window?.subtitle = tab?.subtitle ?? ""
    }

    func windowWillClose(_ notification: Notification) {
        for tab in area.allTabs {
            tab.pane?.close(tab)
        }
        AppState.shared.detached.removeAll { $0 === self }
    }
}

// MARK: - Panels: at the edge, as a tab, or in a window

@MainActor
final class PanelManager {
    private(set) lazy var info = InfoPanelViewController()
    private(set) lazy var claude = ClaudePanelViewController()
    private var tabs: [PanelKind: SessionTab] = [:]
    weak var rightPanel: RightPanelViewController?

    func controller(_ kind: PanelKind) -> NSViewController { kind == .info ? info : claude }

    enum Placement { case edge, tab, window }

    func placement(_ kind: PanelKind) -> Placement {
        guard let tab = tabs[kind] else { return .edge }
        return tab.window?.windowController is DetachedWindowController ? .window : .tab
    }

    /// Takes a panel away from the edge and wraps it in a tab, or returns its tab.
    func makeTab(_ kind: PanelKind) -> SessionTab {
        if let tab = tabs[kind] { return tab }
        let vc = controller(kind)
        vc.view.removeFromSuperview()
        vc.removeFromParent()
        let tab = SessionTab(.panel(kind))
        tabs[kind] = tab
        rightPanel?.refresh()
        return tab
    }

    func openAsTab(_ kind: PanelKind) {
        let tab = makeTab(kind)
        if tab.pane == nil { AppState.shared.main?.area.open(tab) } else { AppState.shared.moveToMainWindow(tab) }
        AppState.shared.main?.collapseInspectorIfEmpty()
    }

    func openInNewWindow(_ kind: PanelKind) {
        let tab = makeTab(kind)
        if tab.pane == nil {
            let wc = DetachedWindowController(tab: tab, at: nil)
            AppState.shared.detached.append(wc)
            wc.showWindow(nil)
        } else {
            AppState.shared.moveToNewWindow(tab, at: nil)
        }
        AppState.shared.main?.collapseInspectorIfEmpty()
    }

    func moveToEdge(_ kind: PanelKind) {
        if let tab = tabs[kind], let pane = tab.pane {
            pane.close(tab)  // calls tabClosed
        } else {
            tabClosed(kind)
        }
        AppState.shared.main?.showRightPanel(kind)
    }

    /// The panel's tab was closed, so the panel goes back to the edge.
    func tabClosed(_ kind: PanelKind) {
        if let tab = tabs.removeValue(forKey: kind) { TabRegistry.unregister(tab) }
        let vc = controller(kind)
        vc.view.removeFromSuperview()
        vc.removeFromParent()
        rightPanel?.refresh()
    }

    func show(_ kind: PanelKind) {
        if let tab = tabs[kind], let pane = tab.pane {
            pane.select(tab)
            pane.area?.activePane = pane
            tab.window?.makeKeyAndOrderFront(nil)
        } else {
            AppState.shared.main?.showRightPanel(kind)
        }
    }
}
