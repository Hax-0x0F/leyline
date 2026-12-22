import LeylineFFI
import Testing
@testable import LeylineKit

@Suite struct MergeSheetStateTests {
    private func choice(_ id: UInt32, _ name: String, mine: String? = "a", theirs: String? = "b") -> MergeChoiceInfo {
        MergeChoiceInfo(id: id, place: MergePlace(kind: .field, id: "x", path: nil, name: name), why: .bothChanged,
                        base: "0", mine: mine, theirs: theirs)
    }

    private func plan(_ choices: [MergeChoiceInfo], byHand: Bool = false) -> MergePlanInfo {
        var files = [MergePlanFile(path: "r.yml", changes: [], choices: choices, byHand: nil)]
        if byHand {
            let versions = ConflictFileInfo(path: "n.txt", leyline: false, base: nil, ours: nil, theirs: nil,
                                            working: nil, workingVersion: nil)
            files.append(MergePlanFile(path: "n.txt", changes: [], choices: [], byHand: versions))
        }
        return MergePlanInfo(token: "t", files: files)
    }

    private func preview(canFinish: Bool) -> MergePreviewInfo {
        MergePreviewInfo(missing: [], unfit: [], problems: [], edited: [], results: [], canFinish: canFinish)
    }

    @Test func finishNeedsEveryChoiceAndAPreviewOfExactlyThoseChoices() {
        var state = MergeSheetState(plan: plan([choice(1, "address")]))
        #expect(state.picked.isEmpty && state.open == 1)
        state.set(preview: preview(canFinish: true), for: [])
        #expect(!state.canFinish, "a choice is open")
        state.pick(1, .mine)
        #expect(!state.previewIsCurrent && !state.canFinish, "the preview is of other choices")
        state.set(preview: preview(canFinish: true), for: state.picked)
        #expect(state.canFinish)
        state.pick(7, .mine)
        #expect(state.picks.count == 1, "no choice with that id")
    }

    @Test func aFileByHandBlocksFinish() {
        var state = MergeSheetState(plan: plan([], byHand: true))
        state.set(preview: preview(canFinish: true), for: [])
        #expect(state.byHand == ["n.txt"] && !state.canFinish)
    }

    @Test func aNewPlanKeepsOnlyChoicesThatReadAsBefore() {
        var state = MergeSheetState(plan: plan([choice(1, "address"), choice(2, "name")]))
        state.pick(1, .mine)
        state.pick(2, .theirs)
        state.replace(plan: plan([choice(1, "name"), choice(2, "address", theirs: "c")]))
        #expect(state.picks == [1: .theirs], "name keeps its side under its new id; address changed")
        #expect(state.preview == nil)
    }

    @Test func theNameComesFromTheTextAndAHeadingLosesItsMarks() {
        #expect(MergeNames.name(in: "schema: x\nname: \"router01\"\n") == "router01")
        #expect(MergeNames.name(in: "---\ntitle: Restart\n---\n# Other\n") == "Restart")
        #expect(MergeNames.name(in: "intro\n# Backups\n") == "Backups")
        #expect(MergeNames.name(in: "  name: nested\n") == nil)
        #expect(MergeNames.heading("(body) ## Steps") == "Steps")
        #expect(MergeNames.heading("") == nil)
    }
}
