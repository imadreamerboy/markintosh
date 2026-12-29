import CoreGraphics
import Foundation
import Testing
@testable import MarkdownCore

private func line(_ value: String, _ x: CGFloat, _ y: CGFloat, width: CGFloat = 0.1) -> Fragment {
    Fragment(text: value, box: CGRect(x: x, y: y, width: width, height: 0.025))
}

@Test func unruledDataUsesCoordinatesInsteadOfTranscriptOrder() throws {
    let cells = [line("Pier", 0.1, 0.7), line("Bay", 0.1, 0.6), line("Zone", 0.1, 0.8),
                 line("Change", 0.65, 0.8), line("+4%", 0.65, 0.6), line("- 8%", 0.65, 0.7)]
    let markdown = try Layout.markdown(cells)
    let rows = markdown.components(separatedBy: "\n").map {
        $0.split(separator: "|").map { String($0).trimmed }
    }
    #expect(rows.count == 4)
    #expect(rows.first == ["Zone", "Change"])
    #expect(rows.dropFirst(2).first == ["Pier", "-8%"])
    #expect(rows.last == ["Bay", "+4%"])
}

@Test func columnsOfProseAreNotTreatedAsRecords() throws {
    let cells = [line("Left", 0.05, 0.8), line("Right", 0.57, 0.8),
                 line("Second paragraph in left column.", 0.05, 0.6, width: 0.35),
                 line("Third paragraph in right column.", 0.57, 0.7, width: 0.35),
                 line("First paragraph in left column.", 0.05, 0.7, width: 0.35),
                 line("Fourth paragraph in right column.", 0.57, 0.6, width: 0.35)]
    let markdown = try Layout.markdown(cells)
    #expect(!markdown.contains("|"))
    #expect(try #require(markdown.range(of: "Second")).lowerBound < #require(markdown.range(of: "Third")).lowerBound)
}

@Test func aTiltedReceiptKeepsTheCreditAndSubtotalInTheirRows() {
    var cells: [Fragment] = []
    let rows = [["Item", "Quantity", "Net"], ["Postage", "1", "3.25"],
                ["Refund", "1", "-4.50"], ["Total", "", "-1.25"]]
    for (i, row) in rows.enumerated() {
        for (j, value) in row.enumerated() where !value.isEmpty {
            let x = 0.1 + CGFloat(j) * 0.30
            cells.append(line(value, x, 0.8 - CGFloat(i) * 0.05 + x * 0.04))
        }
    }
    #expect(TableGeometry.aligned(cells.reversed()) == rows)
    #expect(TableGeometry.aligned(cells + [cells[1]]) == nil)
}

@Test func repeatedDigitalIDsStayWithTheirMeasurement() throws {
    let fragments = [line("ID01", 0.06, 0.7), line("ID02", 0.06, 0.65),
                     line("Reading 1 from an offshore station.", 0.2, 0.7, width: 0.58),
                     line("Reading 2 from an offshore station.", 0.2, 0.65, width: 0.58)]
    let text = try Layout.markdown(fragments)
    #expect(text.contains("ID01 Reading 1"))
    #expect(text.contains("ID02 Reading 2"))
}

@Test func numberedHeadingDoesNotInterleaveTwoColumns() throws {
    let label = Fragment(text: "Marginal publication date",
                         box: CGRect(x: 0.02, y: 0.5, width: 0.04, height: 0.38))
    let pieces = [label, line("An opening paragraph on the left.", 0.12, 0.9, width: 0.36),
                  line("1", 0.12, 0.8), line("Background", 0.25, 0.8),
                  line("The final paragraph on the left.", 0.12, 0.7, width: 0.36),
                  line("Right column begins over here.", 0.52, 0.9, width: 0.36),
                  line("Another paragraph on the right.", 0.52, 0.8, width: 0.36),
                  line("The final one on this page.", 0.52, 0.7, width: 0.36)]
    let markdown = try Layout.markdown(pieces)
    #expect(markdown.contains("1 Background\n\nThe final paragraph on the left.\n\nRight column"))
    #expect(markdown.hasSuffix("\n\nMarginal publication date"))
}

@Test func softWrapsUseSpellingFromThePageAndKeepRealHyphens() throws {
    let pieces = [line("The survey records a tempera-", 0.11, 0.90, width: 0.6),
                  line("ture change at the northern shore.", 0.11, 0.87, width: 0.6),
                  line("Repeat the temperature measurement.", 0.11, 0.78, width: 0.6),
                  line("This reading is part of a long-", 0.11, 0.70, width: 0.6),
                  line("term study.", 0.11, 0.67, width: 0.46)]
    let markdown = try Layout.markdown(pieces)
    #expect(markdown.contains("a temperature change"))
    #expect(markdown.contains("shore.\n\nRepeat"))
    #expect(markdown.contains("a long-term study."))
}

@Test func layoutKeepsShortTextAndDigitalIdentifiersSeparate() throws {
    let pieces = [line("Report 307", 0.12, 0.74), line("Report 308", 0.12, 0.70),
                  line("The first signed record is complete.", 0.12, 0.66, width: 0.75),
                  line("• A new record begins here.", 0.12, 0.63, width: 0.70)]
    #expect(try Layout.markdown(pieces).contains("Report 307\n\nReport 308\n\n"))
    #expect(try Layout.markdown(pieces).contains("complete.\n\n•"))
}

@Test func dottedLabelsDoNotAbsorbTheFirstValue() throws {
    let labels = ["April . . . . . . . . . .719", "June (r)......... -4.25", "July........... 1,006"]
    let rows = labels.enumerated().flatMap { i, label in
        let y = 0.8 - CGFloat(i) * 0.05
        return [line(label, 0.1, y, width: 0.30), line("20", 0.44, y),
                line("3.4", 0.60, y), line("56", 0.77, y)]
    }
    let markdown = try Layout.markdown(rows)
    let cells = markdown.components(separatedBy: "\n").dropFirst(2).map {
        $0.split(separator: "|").map { String($0).trimmed }
    }
    #expect(cells.map { Array($0.prefix(2)) } == [["April","719"],["June (r)","-4.25"],["July","1,006"]])
    #expect(try Layout.markdown([line("Preface...........15", 0.1, 0.7)]) == "Preface...........15")
}
