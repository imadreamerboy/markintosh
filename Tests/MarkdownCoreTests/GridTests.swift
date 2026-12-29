import CoreGraphics
import Foundation
import Testing
@testable import MarkdownCore

private func style(rows: Int, columns: [Int]) throws -> GridScan.Style {
    let image = try PageReader.whitePaper(1536, 2048) { context in
        context.setFillColor(gray: 0, alpha: 1)
        for i in 0..<rows {
            for x in columns { context.fill(CGRect(x: x, y: 90 + 28 * i, width: 72, height: 14)) }
        }
    }
    return GridScan.style(of: image)
}

@Test func gridResolutionFollowsThePrintedLines() throws {
    let columns = [98, 420, 745, 910, 1128, 1314]
    #expect(try style(rows: 14, columns: columns) == .ordinary)
    #expect(try style(rows: 30, columns: columns) == .grid)
    #expect(try style(rows: 60, columns: columns) == .fineGrid)
    #expect(try style(rows: 30, columns: [100, 750, 1230]) == .smallPrint)
    #expect(try style(rows: 30, columns: [100, 600, 1230]) == .splitGrid)
    let pairs = [68, 225, 402, 590, 843, 1010, 1187, 1360]
    #expect(try style(rows: 36, columns: pairs) == .fineGrid)
    #expect(try style(rows: 36, columns: pairs + [730]) == .grid)
}

private func sampleGrid() throws -> (RuledGrid, [Fragment], [Fragment]) {
    let image = try PageReader.whitePaper(500, 500) { _ in }
    let grid = RuledGrid(image: image, height: 500,
                         columns: [0.30, 0.42, 0.54, 0.66, 0.78, 0.90], bands: [
                            .init(page: 80..<90, sheet: 30..<40, complete: true),
                            .init(page: 100..<110, sheet: 50..<60, complete: true),
                         ])
    var rows = [Fragment]()
    var observations = [Fragment]()
    for row in 0...1 {
        let label = row == 0 ? "North" : "South"
        let y = 0.82 - 0.04 * Double(row)
        rows.append(Fragment(text: label + " 12 -46 120 X X",
                             box: CGRect(x: 0.09, y: y + 0.10, width: 0.51, height: 0.02)))
        observations.append(Fragment(text: label, box: CGRect(x: 0.09, y: y, width: 0.13, height: 0.02)))
        for (i, n) in ["12", "-46", "120"].enumerated() {
            observations.append(Fragment(text: n, box: CGRect(x: 0.32 + Double(i) * 0.12, y: y, width: 0.07, height: 0.02)))
        }
    }
    observations.append(Fragment(text: "x ×", box: CGRect(x: 0.76, y: 0.78, width: 0.023, height: 0.06)))
    return (grid, rows, observations)
}

@Test func verticalDuplicateCanOverlapARuleByAFewPixels() throws {
    let (grid, rows, observations) = try sampleGrid()
    let text = try Layout.markdown(grid.merge(lines: rows, original: observations))
    #expect(text.contains("| North | 12  | -46 | 120 | X   | X   |"))
    #expect(text.contains("| South | 12  | -46 | 120 | X   | X   |"))
    #expect(!text.contains("x ×"))
}

@Test func gridNeverFillsFromNeighbouringRowsOrOverridesASignConflict() throws {
    let (grid, rows, observations) = try sampleGrid()
    var changed = rows
    changed[0].text = "North 12 +46 120 X X"
    let conflict = grid.merge(lines: changed, original: observations)
    #expect(!conflict.contains { $0.text == "+46" })
    #expect(conflict.contains { $0.text == "x ×" })
    #expect(conflict.filter { $0.text == "X" }.count == 2)
    changed[0].text = "North 12 -46 120 X"
    let incomplete = grid.merge(lines: changed, original: observations)
    #expect(incomplete.filter { $0.text == "X" }.count == 2)
    var other = observations
    other[other.count - 1].text = "Y X"
    #expect(grid.merge(lines: rows, original: other).contains { $0.text == "Y X" && $0.checkFigure })
}

@Test func shortCellsCanOnlyBeFilledAtTheirObservedPosition() throws {
    var lines: [Fragment] = []
    let rows = [["Code", "Description", "Rate"], ["UP", "Upland", "14.09"],
                ["", "Riverside", "99.80"], ["WS", "Waterside", "1.20"]]
    func label(_ text: String, _ row: Int, _ column: Int) -> Fragment {
        Fragment(text: text, box: CGRect(x: 0.1 + Double(column) * 0.3, y: 0.9 - Double(row) * 0.05,
                                          width: 0.11, height: 0.03))
    }
    for (row, group) in rows.enumerated() {
        for (column, text) in group.enumerated() where !text.isEmpty {
            lines.append(label(text, row, column))
        }
    }
    let revised = TableGeometry.fillingBlanks(rows, lines: lines,
                                               additional: [label("RV", 2, 0), label("9.80", 2, 2)])
    try #require(revised.count == rows.count)
    #expect(revised[2] == ["RV", "Riverside", "99.80"])
    #expect(TableGeometry.fillingBlanks(rows, lines: lines, additional: [label("RV", 3, 0)]) == rows)
    #expect(TableGeometry.fillingBlanks(rows, lines: lines,
                                        additional: [label("RV", 2, 0), label("XX", 2, 0)]) == rows)
}

@Test func alignmentKeepsPopulatedAmountsAndOnlySeparatesAdjacentLines() {
    let original = [["", "Total\n−7"], ["Site\nPier", ""], ["Canal", "+9"]]
    let aligned = [["Site", "Total"], ["Pier", "−7"], ["Canal", "+9"]]
    #expect(TableGeometry.preservesCells(original, in: aligned))
    for changed in [
        [["Site", "Total"], ["Pier", "−7"], ["Canal", "-9"]],
        [["Site", "Total"], ["Pier", "+7"], ["Canal", "+9"]],
        [["Site", "Total"], ["−7", "Pier"], ["Canal", "+9"]],
        [["Site", "Total"], ["Pier", "−7"]],
        [["Site"], ["Pier"], ["Canal"]],
    ] {
        #expect(!TableGeometry.preservesCells(original, in: changed))
    }
}

@Test func twoColumnsOfSentencesAreReadDownThePage() throws {
    let rows = [
        ["Seashore", "Hillside"],
        ["The first long line wraps", "The second column also wraps"],
        ["across the page and", "across multiple lines and"],
        ["ends with these words.", "ends with more words."],
        ["The next paragraph starts", "The final note starts here"],
        ["with some new words", "and continues on the"],
        ["and a final observation.", "last line of the page."],
    ]
    let output = try #require(TableGeometry.columnsOfProse(rows))
    #expect(output.contains("line wraps across the page and ends"))
    #expect(output.contains("and a final observation.\n\nHillside\n\nThe second"))
    #expect(TableGeometry.columnsOfProse(rows.map { [$0[0], "17.55"] }) == nil)
    #expect(TableGeometry.columnsOfProse(rows.map { [$0[0], $0[1], "More data"] }) == nil)
    #expect(TableGeometry.columnsOfProse(Array(repeating: ["North shore of bay", "South shore of bay"], count: 8)) == nil)
}

@Test func recoveringARowLeavesNearbyMarginNotesAlone() throws {
    let (grid, rows, observations) = try sampleGrid()
    let outside = [
        Fragment(text: "See 4", box: CGRect(x: 0.92, y: 0.82, width: 0.07, height: 0.02)),
        Fragment(text: "Note", box: CGRect(x: 0, y: 0.78, width: 0.045, height: 0.02)),
    ]
    let merged = grid.merge(lines: rows, original: observations + outside)
    #expect(merged.contains { $0.text == "See 4" })
    #expect(merged.contains { $0.text == "Note" })
    #expect(merged.filter { $0.text == "X" }.count == 4)
}

@Test func verticalDividersCanJoinEveryBaselineOnARuledPage() throws {
    let image = try PageReader.whitePaper(1536, 2048) { context in
        context.setFillColor(gray: 0, alpha: 1)
        for x in stride(from: 360, to: 1470, by: 80) {
            context.fill(CGRect(x: x, y: 170, width: 4, height: 1590))
            for y in stride(from: 210, to: 1640, by: 30) {
                context.fill(CGRect(x: x + 24, y: y, width: 30, height: 15))
            }
        }
    }
    #expect(GridScan.style(of: image) == .grid)
}

@Test func decomposingMarkersRequiresIndependentInkInEachNarrowCell() throws {
    let (sample, _, original) = try sampleGrid()
    var bands = sample.bands
    let spans: [ClosedRange<CGFloat>] = [0.32...0.39, 0.44...0.51, 0.56...0.63,
                                         0.74...0.76, 0.86...0.88, 0.94...0.96]
    bands[0].ink = spans
    let line = Fragment(text: "North 12 -46 120 XX X",
                        box: CGRect(x: 0.09, y: 0.92, width: 0.51, height: 0.02))
    func merge(_ bands: [RuledGrid.Band], _ text: Fragment) -> [Fragment] {
        let grid = RuledGrid(image: sample.image, height: 500, columns: sample.columns + [0.98], bands: bands)
        return grid.merge(lines: [text], original: original)
    }
    let recovered = merge(bands, line)
    #expect(recovered.filter { $0.text == "X" }.count == 3)
    #expect(recovered.contains { $0.checkFigure })
    var different = line
    different.text = "North 12 -46 120 YX X"
    #expect(!merge(bands, different).contains { $0.ruledLabel })
    bands[0].ink[3] = 0.67...0.77
    #expect(!merge(bands, line).contains { $0.ruledLabel })
    bands[0].ink = []
    #expect(!merge(bands, line).contains { $0.ruledLabel })
}

@Test func stackedFiguresAreDeduplicatedOnlyAtTheSamePrintedPosition() throws {
    let (sample, _, original) = try sampleGrid()
    var bands = sample.bands
    for i in bands.indices {
        bands[i].ink = [0.32...0.39, 0.44...0.51, 0.56...0.63, 0.762...0.780, 0.86...0.88]
    }
    let grid = RuledGrid(image: sample.image, height: 500, columns: sample.columns, bands: bands)
    let rows = [Fragment(text: "North 12 -46 120 71 X", box: CGRect(x: 0.09, y: 0.92, width: 0.51, height: 0.02)),
                Fragment(text: "South 12 -46 120 63 X", box: CGRect(x: 0.09, y: 0.88, width: 0.51, height: 0.02))]
    var observations = original
    observations[observations.count - 1].text = "783"
    let results = grid.merge(lines: rows, original: observations)
    #expect(!results.contains { $0.text == "783" })
    #expect(results.contains { $0.text == "71" } && results.contains { $0.text == "63" })
    #expect(results.contains { $0.checkFigure })
    observations[observations.count - 1].box.origin.x = 0.71
    #expect(grid.merge(lines: rows, original: observations).contains { $0.text == "783" })
    observations[observations.count - 1].box.origin.x = 0.76
    observations[observations.count - 1].text = "−783"
    #expect(grid.merge(lines: rows, original: observations).contains { $0.text == "−783" })
}
