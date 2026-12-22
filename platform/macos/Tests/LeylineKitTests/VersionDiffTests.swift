import Testing
@testable import LeylineKit

/// What the merge sheet shows of the three versions of a place.
struct VersionDiffTests {
    private func lines(_ column: DiffColumn?) -> [String] {
        (column?.rows ?? []).map { row in
            switch row.content {
            case let .gap(count): "~\(count)"
            case let .line(.same, spans): " " + spans.map(\.text).joined()
            case let .line(.removed, spans): "-" + spans.map(\.text).joined()
            case let .line(.added, spans): "+" + spans.map(\.text).joined()
            }
        }
    }

    private func changed(_ column: DiffColumn?, _ kind: DiffRow.Kind) -> [String] {
        (column?.rows ?? []).flatMap { row -> [String] in
            guard case let .line(k, spans) = row.content, k == kind else { return [] }
            return spans.filter(\.changed).map(\.text)
        }
    }

    private static let long = (1...200).map { "line \($0)" }.joined(separator: "\n")

    @Test func aLongTextIsFoldedAroundTheChangeAndStartsThere() {
        let mine = Self.long.replacingOccurrences(of: "line 150\n", with: "line one hundred and fifty\n")
        let theirs = Self.long + "\nline 201"
        let compared = VersionComparison(base: Self.long, mine: mine, theirs: theirs, all: false)
        #expect(compared.folds)
        #expect(lines(compared.mine) == [
            "~147", " line 148", " line 149", "-line 150", "+line one hundred and fifty", " line 151", " line 152",
            "~46", " line 199", " line 200",
        ])
        #expect(lines(compared.theirs) == [
            "~147", " line 148", " line 149", " line 150", " line 151", " line 152", "~46", " line 199", " line 200",
            "+line 201",
        ])
        #expect(lines(compared.before) == [
            "~147", " line 148", " line 149", " line 150", " line 151", " line 152", "~46", " line 199", " line 200",
        ])
        // The line before the change is at the top.
        #expect(compared.mine?.start == 2)
        #expect(compared.theirs?.start == 8)
        #expect(compared.before?.start == 2)
    }

    @Test func showAllFoldsNothingAndStillStartsAtTheChange() {
        let mine = Self.long.replacingOccurrences(of: "line 150\n", with: "other\n")
        let compared = VersionComparison(base: Self.long, mine: mine, theirs: Self.long, all: true)
        #expect(compared.folds, "there is something to fold again")
        #expect(compared.before?.rows.count == 200)
        #expect(compared.mine?.rows.count == 201)
        #expect(compared.mine?.start == 148)
    }

    @Test func oneWordChangedInALongLineStaysWithItsNeighbours() {
        let words = (1...120).map { "word\($0)" }
        let base = words.joined(separator: " ")
        let mine = base.replacingOccurrences(of: "word90 ", with: "other ")
        let compared = VersionComparison(base: base, mine: mine, theirs: base, all: false)
        #expect(changed(compared.mine, .removed) == ["word90"])
        #expect(changed(compared.mine, .added) == ["other"])
        for column in [compared.before, compared.mine] {
            for row in column?.rows ?? [] {
                #expect(row.text.count < 80, "\(row.text)")
                #expect(row.text.hasPrefix("…") && row.text.hasSuffix("…"), "\(row.text)")
                #expect(row.text.contains("word89 ") && row.text.contains(" word91"), "\(row.text)")
            }
        }
        #expect(compared.folds)
        let all = VersionComparison(base: base, mine: mine, theirs: base, all: true)
        #expect(all.mine?.rows.map(\.text) == [base, mine])
    }

    @Test func oneWordChangedInAHugeLineIsStillFound() {
        let base = (1...20_000).map { "word\($0)" }.joined(separator: " ")
        let mine = base.replacingOccurrences(of: "word15000 ", with: "other ")
        let compared = VersionComparison(base: base, mine: mine, theirs: base, all: false)
        #expect(changed(compared.mine, .added) == ["other"])
        #expect(compared.mine?.rows.allSatisfy { $0.text.count < 80 } == true)
    }

    @Test func wordsPutIntoALongLineKeepThePlaceInTheOldOne() {
        let base = (1...60).map { "word\($0)" }.joined(separator: " ")
        let mine = base.replacingOccurrences(of: "word50 ", with: "word50 not ")
        let compared = VersionComparison(base: base, mine: mine, theirs: nil, all: false)
        #expect(changed(compared.mine, .added) == ["not "] || changed(compared.mine, .added) == [" not"])
        #expect(changed(compared.mine, .removed) == [""])
        #expect(compared.mine?.rows.first?.text.contains("word50") == true)
        #expect(compared.before?.rows.first?.text.contains("word50") == true)
        #expect(compared.theirs == nil)
    }

    @Test func aRemovedSideHasNoColumnAndTheOtherIsCompared() {
        let compared = VersionComparison(base: "a\nb\nc", mine: nil, theirs: "a\nB\nc", all: false)
        #expect(compared.mine == nil)
        #expect(lines(compared.theirs) == [" a", "-b", "+B", " c"])
        #expect(lines(compared.before) == [" a", " b", " c"])
        #expect(!compared.folds)
    }

    @Test func withNoVersionBeforeThereIsNothingToCompare() {
        let compared = VersionComparison(base: nil, mine: Self.long, theirs: "x", all: false)
        #expect(!compared.compared && !compared.folds)
        #expect(compared.before == nil)
        #expect(compared.mine?.rows.count == 200 && compared.mine?.start == nil)
        #expect(lines(compared.theirs) == [" x"])
    }

    @Test func equalTextsHaveNoMarks() {
        let compared = VersionComparison(base: Self.long, mine: Self.long, theirs: Self.long, all: false)
        #expect(!compared.folds)
        #expect(compared.mine?.rows.count == 200 && compared.mine?.start == nil)
        #expect(compared.mine?.onlyEndings == false)
        #expect(changed(compared.mine, .added).isEmpty)
    }

    @Test func lineEndingsAreNotChangesOfLinesButAreSaid() {
        let compared = VersionComparison(base: "a\nb\n", mine: "a\r\nb\r\n", theirs: "a\nb", all: false)
        #expect(lines(compared.mine) == [" a", " b"])
        #expect(compared.mine?.onlyEndings == true)
        #expect(compared.theirs?.onlyEndings == true)
        #expect(VersionComparison.lines("a\r\n\r\nb\rc\u{2028}d\n") == ["a", "", "b", "c", "d"])
    }

    @Test func aDifferenceThatCannotBeSeenIsStillAChange() {
        // Both show as the same replacement character, or look alike.
        for (base, mine) in [("a\u{200B}b", "a\u{2060}b"), ("x\u{E9}y", "xe\u{301}y"), ("a b", "a b ")] {
            let compared = VersionComparison(base: base, mine: mine, theirs: base, all: false)
            #expect(compared.mine?.rows.count == 2, "\(mine.unicodeScalars.map(\.value))")
        }
    }

    @Test func aLineRewrittenIsNotMarkedWordByWord() {
        let compared = VersionComparison(base: "Old copies are removed.", mine: "Check the disk before", theirs: nil, all: false)
        #expect(lines(compared.mine) == ["-Old copies are removed.", "+Check the disk before"])
        #expect(changed(compared.mine, .added).isEmpty && changed(compared.mine, .removed).isEmpty)
    }

    @Test func aTextTooLargeToCompareIsAllChanged() {
        let base = (1...3000).map { "a\($0)" }.joined(separator: "\n")
        let mine = (1...3000).map { "b\($0)" }.joined(separator: "\n")
        let compared = VersionComparison(base: base, mine: mine, theirs: base, all: false)
        #expect(compared.mine?.rows.count == 6000)
        #expect(compared.mine?.start == 0)
    }
}
