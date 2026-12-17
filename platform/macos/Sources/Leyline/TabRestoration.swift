import AppKit
import Foundation

/// The tabs that were open at the last quit, restored at launch without
/// connecting any of them (ADR 0033, section 2; HIG, Launching: "Restore as
/// much granular prior state as possible"). Only places are kept: which
/// space, resource, note or access entry, never what a session showed.
struct SavedTab: Codable, Equatable {
    enum Kind: String, Codable { case session, document, resource, overview }
    /// The workspace's `dataID`: its id from `leyline.yml`, or its folder.
    var workspace: String
    var kind: Kind
    /// A file or path; for an overview, the space's folder.
    var a: String
    /// A session's access entry, or an overview's location file.
    var b: String?
    var selected = false
    var preview = false

    static let key = "LeylineOpenTabs"

    static func load(_ defaults: UserDefaults = .standard) -> [SavedTab] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([SavedTab].self, from: $0) } ?? []
    }

    static func save(_ tabs: [SavedTab], _ defaults: UserDefaults = .standard) {
        if tabs.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(try? JSONEncoder().encode(tabs), forKey: key) }
    }
}

extension MainWindowController {
    /// The tabs as they are, in order.
    func savedTabs() -> [SavedTab] {
        let active = selected
        return tabs.compactMap { tab in
            guard let workspace = WorkspaceStore.shared.workspace(tab.content.workspace) else { return nil }
            let id = workspace.dataID
            var saved: SavedTab
            switch tab.content {
            case let .session(_, file, access): saved = SavedTab(workspace: id, kind: .session, a: file, b: access)
            case let .document(_, path): saved = SavedTab(workspace: id, kind: .document, a: path)
            case let .resource(_, file): saved = SavedTab(workspace: id, kind: .resource, a: file)
            case let .overview(_, space, location): saved = SavedTab(workspace: id, kind: .overview, a: space, b: location)
            }
            saved.selected = tab === active
            saved.preview = tab.isPreview
            return saved
        }
    }

    /// Keeps the open tabs for the next launch. Only the app's own window
    /// does (`remembersTabs`), not a test's.
    func rememberTabs() {
        guard remembersTabs, !restoringTabs else { return }
        SavedTab.save(savedTabs())
    }

    /// Opens the tabs of the last quit in the workspaces that are open now,
    /// none of them connected. Returns whether any came back.
    @discardableResult
    func restoreTabs(_ saved: [SavedTab] = SavedTab.load()) -> Bool {
        restoringTabs = true
        defer { restoringTabs = false }
        var selectedTab: TabContent?
        var restored = false
        for item in saved {
            guard let workspace = WorkspaceStore.shared.workspaces.first(where: { $0.dataID == item.workspace }) else { continue }
            let content: TabContent
            switch item.kind {
            case .session:
                guard workspace.resourceNode(item.a) != nil else { continue }
                openAccess(workspace, file: item.a, accessID: item.b ?? "", connect: false)
                content = .session(workspace: workspace.id, file: item.a, access: item.b ?? "")
            case .document:
                guard workspace.core.hasDocument(path: item.a) else { continue }
                content = .document(workspace: workspace.id, path: item.a)
                show(content, keep: !item.preview)
            case .resource:
                guard workspace.resourceNode(item.a) != nil else { continue }
                content = .resource(workspace: workspace.id, file: item.a)
                show(content)
            case .overview:
                guard workspace.space(item.a) != nil else { continue }
                content = .overview(workspace: workspace.id, space: item.a, locationFile: item.b)
                show(content)
            }
            restored = restored || tabs.contains { $0.content == content }
            if item.selected { selectedTab = content }
        }
        if let selectedTab, let tab = tabs.first(where: { $0.content == selectedTab }) { select(tab, force: true) }
        DebugBridge.log("tabs restored count=\(tabs.count)")
        return restored
    }
}
