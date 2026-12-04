import Foundation

/// The session area's tab groups (ADR 0020, Layout): one or more groups side
/// by side, left to right, each with its own tabs and its own selected tab.
/// One group has focus; its selected tab is the active tab, which the tree
/// follows and the menu commands act on. A group that loses its last tab
/// closes, except the last group, which stays and is empty.
///
/// This is only the arrangement. The shell draws it (TabGroupView) and owns
/// what each tab shows. `ID` is the tab's identity.
public struct TabGroups<ID: Hashable>: Equatable {
    public struct Group: Equatable, Identifiable {
        /// Stable while the group exists, so the shell can keep its view.
        public let id: Int
        public fileprivate(set) var tabs: [ID]
        public fileprivate(set) var selected: ID?
    }

    /// A side of a group, where a dragged tab makes a new group.
    public enum Side: Equatable, Sendable {
        case leading, trailing
    }

    public private(set) var groups: [Group]
    /// The index of the group with focus.
    public private(set) var focused: Int
    /// Tabs in the order they were last active, the most recent last.
    private var recency: [ID] = []
    private var nextGroupID = 1

    public init() {
        groups = [Group(id: 0, tabs: [], selected: nil)]
        focused = 0
    }

    /// The selected tab of the group with focus.
    public var active: ID? { groups[focused].selected }

    /// Every tab, group by group, left to right.
    public var allTabs: [ID] { groups.flatMap(\.tabs) }

    public var isEmpty: Bool { allTabs.isEmpty }

    /// The index of the group that holds `tab`.
    public func group(of tab: ID) -> Int? { groups.firstIndex { $0.tabs.contains(tab) } }

    /// Of `candidates`, the tab that was active most recently. Open goes
    /// there when an entry already has several tabs.
    public func mostRecent(among candidates: [ID]) -> ID? {
        let wanted = Set(candidates)
        return recency.last { wanted.contains($0) } ?? candidates.first
    }

    // MARK: Changes

    /// Adds a tab at the end of a group (the one with focus by default),
    /// selects it and gives its group focus. A tab that is already here is
    /// only selected.
    public mutating func add(_ tab: ID, toGroup index: Int? = nil) {
        guard group(of: tab) == nil else { return select(tab) }
        let g = index.map { min(max($0, 0), groups.count - 1) } ?? focused
        groups[g].tabs.append(tab)
        groups[g].selected = tab
        focus(g)
    }

    /// Selects a tab in its group and gives that group focus.
    public mutating func select(_ tab: ID) {
        guard let g = group(of: tab) else { return }
        groups[g].selected = tab
        focus(g)
    }

    /// Gives a group focus. Its selected tab becomes the active tab.
    public mutating func focus(_ index: Int) {
        guard groups.indices.contains(index) else { return }
        focused = index
        if let tab = groups[index].selected { touch(tab) }
    }

    /// Focus moves to the next group (`by: 1`) or the previous (`by: -1`),
    /// and wraps around, as Show Next Tab does for tabs.
    public mutating func focusNeighbour(by step: Int) {
        guard groups.count > 1 else { return }
        focus(((focused + step) % groups.count + groups.count) % groups.count)
    }

    /// Removes a tab. Its group selects the tab next to it; a group left
    /// without tabs closes, unless it is the only one, and focus then goes
    /// to the group that took its place.
    public mutating func remove(_ tab: ID) {
        recency.removeAll { $0 == tab }
        guard let g = group(of: tab) else { return }
        take(tab, from: g)
        if groups[g].tabs.isEmpty, groups.count > 1 {
            groups.remove(at: g)
            if focused > g || focused == groups.count { focused -= 1 }
            focus(focused)
        } else if g == focused, let selected = groups[g].selected {
            touch(selected)
        }
    }

    /// Whether `tab` dropped at `side` of group `target` would change the
    /// layout. Dragging a group's only tab to its own edge would not.
    public func canSplit(_ tab: ID, side: Side, of target: Int) -> Bool {
        guard let from = group(of: tab), groups.indices.contains(target) else { return false }
        return !(groups[from].tabs.count == 1 && (from == target || from == target + (side == .leading ? -1 : 1)))
    }

    /// Moves a tab into a new group at one side of group `target` (dragging
    /// it to that group's edge), selects it and gives the new group focus.
    /// The group that it left closes if it is now empty.
    public mutating func split(_ tab: ID, side: Side, of target: Int) {
        guard canSplit(tab, side: side, of: target), let from = group(of: tab) else { return }
        let targetID = groups[target].id
        take(tab, from: from)
        groups.removeAll { $0.tabs.isEmpty && $0.id != targetID }
        guard let t = groups.firstIndex(where: { $0.id == targetID }) else { return }
        let at = side == .leading ? t : t + 1
        groups.insert(Group(id: nextGroupID, tabs: [tab], selected: tab), at: at)
        nextGroupID += 1
        focus(at)
    }

    /// Whether Move Tab to New Group can move this tab: its group keeps
    /// another tab.
    public func canMoveToNewGroup(_ tab: ID) -> Bool {
        guard let g = group(of: tab) else { return false }
        return groups[g].tabs.count > 1
    }

    /// Move Tab to New Group: a new group to the right of the tab's own.
    public mutating func moveToNewGroup(_ tab: ID) {
        guard let g = group(of: tab), canMoveToNewGroup(tab) else { return }
        split(tab, side: .trailing, of: g)
    }

    /// Moves a tab into group `target` at `position` (the end by default),
    /// selects it and gives that group focus. Within its own group it only
    /// changes place. The group that it left closes if it is now empty.
    public mutating func move(_ tab: ID, toGroup target: Int, at position: Int? = nil) {
        guard let from = group(of: tab), groups.indices.contains(target) else { return }
        let targetID = groups[target].id
        var position = position
        if from == target, let p = position, let old = groups[from].tabs.firstIndex(of: tab), old < p {
            position = p - 1
        }
        take(tab, from: from)
        groups.removeAll { $0.tabs.isEmpty && $0.id != targetID }
        guard let t = groups.firstIndex(where: { $0.id == targetID }) else { return }
        let p = min(max(position ?? groups[t].tabs.count, 0), groups[t].tabs.count)
        groups[t].tabs.insert(tab, at: p)
        groups[t].selected = tab
        focus(t)
    }

    /// Whether the tab can move to the next or previous group: there is one,
    /// or its group keeps another tab, so a new group can be made there.
    public func canMoveToNeighbour(_ tab: ID, by step: Int) -> Bool {
        guard let g = group(of: tab) else { return false }
        return groups.indices.contains(g + step) || groups[g].tabs.count > 1
    }

    /// Move Tab to Next Group (`by: 1`) or Previous Group (`by: -1`): into
    /// the group beside it, or into a new group on that side when there is
    /// none.
    public mutating func moveToNeighbour(_ tab: ID, by step: Int) {
        guard let g = group(of: tab), canMoveToNeighbour(tab, by: step) else { return }
        if groups.indices.contains(g + step) {
            move(tab, toGroup: g + step)
        } else {
            split(tab, side: step < 0 ? .leading : .trailing, of: g)
        }
    }

    // MARK: Private

    /// Takes a tab out of a group; the group selects the tab that took its
    /// place, or the one before it at the end.
    private mutating func take(_ tab: ID, from g: Int) {
        guard let i = groups[g].tabs.firstIndex(of: tab) else { return }
        groups[g].tabs.remove(at: i)
        if groups[g].selected == tab {
            groups[g].selected = groups[g].tabs.isEmpty ? nil : groups[g].tabs[min(i, groups[g].tabs.count - 1)]
        }
    }

    private mutating func touch(_ tab: ID) {
        recency.removeAll { $0 == tab }
        recency.append(tab)
    }
}

/// Where opening an access entry goes (ADR 0020, Opening a resource): to a
/// tab that it already has, or to a new tab.
public enum SessionOpenRule {
    public enum Decision<ID: Equatable>: Equatable {
        case goTo(ID)
        case newTab
    }

    /// `existing`: the entry's open tabs. `newTab`: Open in New Tab, or its
    /// Option variants. `mostRecent`: of the entry's tabs, the one active
    /// last. Every SSH, SFTP, Telnet and web tab is its own session, so Open
    /// in New Tab always makes one; plain Open goes to the most recently
    /// active tab of the entry.
    public static func decide<ID: Equatable>(existing: [ID], newTab: Bool, mostRecent: ID?) -> Decision<ID> {
        guard !newTab, let first = existing.first else { return .newTab }
        if let mostRecent, existing.contains(mostRecent) { return .goTo(mostRecent) }
        return .goTo(first)
    }
}
