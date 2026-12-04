import Testing
@testable import LeylineKit

/// The session area's tab groups (ADR 0020, Layout) and where Open goes.
@Suite struct TabGroupsTests {
    private func tabs(_ g: TabGroups<String>) -> [[String]] { g.groups.map(\.tabs) }

    private func three() -> TabGroups<String> {
        var g = TabGroups<String>()
        for t in ["a", "b", "c"] { g.add(t) }
        return g
    }

    @Test func tabsOpenInTheFocusedGroupAndAreSelected() {
        var g = three()
        #expect(tabs(g) == [["a", "b", "c"]])
        #expect(g.active == "c")
        g.select("a")
        #expect(g.active == "a")
        g.add("a")
        #expect(tabs(g) == [["a", "b", "c"]], "a tab that is open is only selected")
    }

    @Test func movingATabToANewGroupSplitsTheArea() {
        var g = three()
        g.select("b")
        #expect(g.canMoveToNewGroup("b"))
        g.moveToNewGroup("b")
        #expect(tabs(g) == [["a", "c"], ["b"]])
        #expect(g.focused == 1 && g.active == "b")
        #expect(g.groups[0].selected == "c", "the group it left selects the tab that took its place")
        #expect(!g.canMoveToNewGroup("b"), "a group's only tab has nowhere to split from")
    }

    @Test func draggingToAnEdgeMakesAGroupOnThatSide() {
        var g = three()
        g.split("a", side: .leading, of: 0)
        #expect(tabs(g) == [["a"], ["b", "c"]])
        g.split("c", side: .trailing, of: 1)
        #expect(tabs(g) == [["a"], ["b"], ["c"]])
        #expect(g.focused == 2)
    }

    @Test func draggingAGroupsOnlyTabToItsOwnEdgeChangesNothing() {
        var g = three()
        g.moveToNewGroup("c")
        #expect(!g.canSplit("c", side: .trailing, of: 1))
        #expect(!g.canSplit("c", side: .leading, of: 1))
        #expect(!g.canSplit("c", side: .trailing, of: 0), "between its own group and the next is where it is")
        #expect(g.canSplit("c", side: .leading, of: 0))
        let before = g
        g.split("c", side: .trailing, of: 1)
        #expect(g == before)
        g.split("c", side: .leading, of: 0)
        #expect(tabs(g) == [["c"], ["a", "b"]])
    }

    @Test func aGroupThatLosesItsLastTabCloses() {
        var g = three()
        g.moveToNewGroup("c")
        g.remove("c")
        #expect(tabs(g) == [["a", "b"]])
        #expect(g.focused == 0 && g.active == "b")
        g.moveToNewGroup("a")
        g.move("a", toGroup: 0)
        #expect(tabs(g) == [["b", "a"]], "moving the last tab out closes the group too")
    }

    @Test func theLastGroupStaysWhenEmpty() {
        var g = TabGroups<String>()
        g.add("a")
        g.remove("a")
        #expect(g.groups.count == 1 && g.isEmpty && g.active == nil)
    }

    @Test func closingTheFocusedGroupFocusesTheOneThatTookItsPlace() {
        var g = three()
        g.moveToNewGroup("b")
        g.split("c", side: .trailing, of: 1)
        #expect(tabs(g) == [["a"], ["b"], ["c"]])
        g.focus(1)
        g.remove("b")
        #expect(tabs(g) == [["a"], ["c"]])
        #expect(g.active == "c")
        g.remove("c")
        #expect(g.active == "a", "the last group closed: focus goes to the one before it")
        g.add("d")
        g.moveToNewGroup("d")
        g.focus(0)
        g.remove("a")
        #expect(g.focused == 0 && g.active == "d", "a group before the focused one closed")
    }

    @Test func focusMovesBetweenGroupsAndWraps() {
        var g = three()
        g.moveToNewGroup("c")
        #expect(g.focused == 1)
        g.focusNeighbour(by: 1)
        #expect(g.focused == 0 && g.active == "b")
        g.focusNeighbour(by: -1)
        #expect(g.focused == 1 && g.active == "c")
        g.select("a")
        #expect(g.focused == 0 && g.active == "a", "selecting a tab focuses its group")
    }

    @Test func aTabMovesToTheNextOrPreviousGroup() {
        var g = three()
        g.moveToNeighbour("a", by: -1)
        #expect(tabs(g) == [["a"], ["b", "c"]], "with no group on that side, a new one is made")
        g.moveToNeighbour("b", by: -1)
        #expect(tabs(g) == [["a", "b"], ["c"]])
        g.moveToNeighbour("c", by: -1)
        #expect(tabs(g) == [["a", "b", "c"]])
        #expect(g.active == "c" && g.focused == 0)
        #expect(g.canMoveToNeighbour("c", by: 1), "a new group can be made on the right")
        var one = TabGroups<String>()
        one.add("x")
        #expect(!one.canMoveToNeighbour("x", by: 1) && !one.canMoveToNeighbour("x", by: -1))
    }

    @Test func aTabDroppedOnItsOwnBarChangesPlace() {
        var g = three()
        g.move("a", toGroup: 0, at: 3)
        #expect(tabs(g) == [["b", "c", "a"]])
        g.move("a", toGroup: 0, at: 0)
        #expect(tabs(g) == [["a", "b", "c"]])
        g.move("c", toGroup: 0, at: 1)
        #expect(tabs(g) == [["a", "c", "b"]])
    }

    @Test func groupIDsStayWhileGroupsChange() {
        var g = three()
        g.moveToNewGroup("c")
        let right = g.groups[1].id
        g.split("a", side: .leading, of: 0)
        #expect(g.groups.map(\.id).last == right)
        #expect(Set(g.groups.map(\.id)).count == 3)
    }

    @Test func theMostRecentlyActiveTabIsKnown() {
        var g = three()
        g.moveToNewGroup("b")
        g.select("a")
        g.select("b")
        #expect(g.mostRecent(among: ["a", "b"]) == "b")
        g.focus(0)
        #expect(g.mostRecent(among: ["a", "b"]) == "a", "focusing a group makes its tab active")
        g.remove("a")
        #expect(g.mostRecent(among: ["a", "b"]) == "b")
        #expect(g.mostRecent(among: ["z"]) == "z", "a tab never active falls back to the first")
    }
}

@Suite struct SessionOpenRuleTests {
    @Test func openGoesToTheMostRecentlyActiveTabOfTheEntry() {
        #expect(SessionOpenRule.decide(existing: [1, 2], newTab: false, mostRecent: 2) == .goTo(2))
        #expect(SessionOpenRule.decide(existing: [1, 2], newTab: false, mostRecent: nil) == .goTo(1))
        #expect(SessionOpenRule.decide(existing: [1, 2], newTab: false, mostRecent: 9) == .goTo(1))
    }

    @Test func openInNewTabAlwaysMakesATab() {
        #expect(SessionOpenRule.decide(existing: [1], newTab: true, mostRecent: 1) == .newTab)
        #expect(SessionOpenRule.decide(existing: [Int](), newTab: false, mostRecent: nil) == .newTab)
    }
}
