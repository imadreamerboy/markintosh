import CoreGraphics
import Testing
@testable import MarkdownCore

/// Same placement, different ink. A numerical column alone must not
/// introduce a decimal point or turn a letter into a zero.
private func extractions(dot: Int?, glyph: Int = 9, raw: String = "17", references: Int = 20) throws -> [Fragment] {
    var lines: [Fragment] = []
    let image = try PageReader.whitePaper(500, 1000) { canvas in
        canvas.setFillColor(gray: 0, alpha: 1)
        for i in 0...32 {
            let y = 40 + i * 27
            let reference = i != 0 && i <= references
            let x = reference || i == 0 ? 290 : 45
            let zero = i == 0 ? glyph : 9
            canvas.fill(CGRect(x: x, y: y, width: zero, height: 15))
            canvas.setFillColor(gray: 1, alpha: 1)
            canvas.fill(CGRect(x: x + 2, y: y + 2, width: zero - 4, height: 11))
            canvas.setFillColor(gray: 0, alpha: 1)
            if let offset = i == 0 ? dot : 0 {
                canvas.fill(CGRect(x: x + 15, y: y + offset, width: 3, height: 3))
            }
            if i == 0 && raw.hasSuffix(".O") {
                canvas.fill(CGRect(x: x + 24, y: y, width: glyph, height: 15))
                canvas.setFillColor(gray: 1, alpha: 1)
                canvas.fill(CGRect(x: x + 26, y: y + 2, width: glyph - 4, height: 11))
                canvas.setFillColor(gray: 0, alpha: 1)
            } else {
                canvas.fill(CGRect(x: x + 24, y: y, width: 5, height: 15))
            }
            let rect = CGRect(x: Double(x) / 500, y: Double(y) / 1000, width: 0.074, height: 0.015)
            lines.append(Fragment(text: i == 0 ? raw : "0.7", box: rect))
        }
    }
    let output = try PrintedDecimals.verify(lines, on: image)
    try #require(output.count == lines.count)
    return output
}

@Test func decimalsRequireAnIsolatedPrintedPointAtTheBaseline() throws {
    let confirmed = try extractions(dot: 0)
    #expect(confirmed[0].text == "1.7" && confirmed[0].checkFigure)
    #expect(try extractions(dot: nil)[0].text == "17")
    #expect(try extractions(dot: 8)[0].text == "17")
    #expect(try extractions(dot: 0, references: 5)[0].text == "17")
}

@Test func letterORequiresAnIndependentZeroOfTheSameShape() throws {
    let confirmed = try extractions(dot: 0, raw: "O.7")
    #expect(confirmed[0].text == "0.7" && confirmed[0].checkFigure)
    #expect(try extractions(dot: 0, glyph: 13, raw: "O.7")[0].text == "O.7")
    #expect(try extractions(dot: 0, raw: "O.7", references: 5)[0].text == "O.7")
    #expect(try extractions(dot: 0, raw: "PO.7")[0].text == "PO.7")
    #expect(try extractions(dot: 0, raw: "0.O")[0].text == "0.0")
    #expect(try extractions(dot: 0, glyph: 13, raw: "0.O")[0].text == "0.O")
    #expect(try extractions(dot: 0, raw: "O.O")[0].text == "O.O")
}

@Test func anUnreportedMarkerNeedsVisibleInkAndAnIndependentReference() throws {
    var lines: [Fragment] = []
    let image = try PageReader.whitePaper(600, 600) { canvas in
        canvas.setFillColor(gray: 0, alpha: 1)
        for i in 0..<14 {
            let y = 16 + 36 * i
            for col in 0..<5 {
                let x = 70 + 100 * col
                let rect = CGRect(x: Double(x) / 600, y: Double(y) / 600, width: 0.05, height: 0.035)
                if col == 4, i < 4 {
                    if i < 3 { canvas.fill(CGRect(x: x + 24, y: y + 3, width: 4, height: 4)) }
                    if i < 2 { canvas.fill(CGRect(x: x + 24, y: y + 14, width: 4, height: 4)) }
                    // Report just one of two colons. One dot and a truly
                    // blank cell in the same column must remain unfilled.
                    if i == 0 { lines.append(Fragment(text: ":", box: rect)) }
                } else {
                    lines.append(Fragment(text: "0.2", box: rect))
                }
            }
        }
    }
    let checked = try PrintedDecimals.verify(lines, on: image)
    let changes = checked.filter(\.checkFigure)
    #expect(changes.map(\.text) == [":"])
    #expect(checked.filter { $0.text == ":" }.count == 2)
    let marker = try #require(changes.first)
    let expectedY: CGFloat = 16 + 36 + 10.5
    #expect(abs(marker.middle.y * CGFloat(image.height) - expectedY) < 0.5)
    lines.removeAll(where: { $0.text == ":" })
    #expect(try !PrintedDecimals.verify(lines, on: image).contains(where: \.checkFigure))
}

private func signCandidates(markY: Int = 5, dashWidth: Int = 5, dashHeight: Int = 2,
                            gap: Int = 2, references: Int = 4) throws -> [Int] {
    var lines: [Fragment] = [], signs: [Int] = []
    let image = try PageReader.whitePaper(480, 960) { context in
        context.setFillColor(gray: 0, alpha: 1)
        for i in 0..<32 {
            let y = 24 * i + 10
            let negative = i > 0 && i <= references
            if i == 0 || negative {
                let w = negative ? 5 : dashWidth
                context.fill(CGRect(x: 200 - (negative ? 2 : gap) - w, y: y + (negative ? 5 : markY),
                                    width: w, height: negative ? 2 : dashHeight))
            }
            context.fill(CGRect(x: 200, y: y, width: 7, height: 15))
            context.fill(CGRect(x: 210, y: y, width: 2, height: 2))
            context.fill(CGRect(x: 215, y: y, width: 8, height: 15))
            let x = negative ? 192 : 200
            let box = CGRect(x: Double(x) / 480, y: Double(y) / 960,
                             width: Double(223 - x) / 480, height: 15.0 / 960)
            lines.append(Fragment(text: negative ? "-3.1" : "2.0", box: box))
        }
    }
    let verified = try PrintedDecimals.verify(lines, on: image) { signs.append($0) }
    #expect(verified.first?.text == "2.0")
    #expect(verified.first?.checkFigure == !signs.isEmpty)
    return signs
}

@Test func dashNeedsPrintedExamplesAndMustBeNextToTheFirstDigit() throws {
    #expect(try signCandidates() == [0])
    #expect(try signCandidates(markY: 0).isEmpty)
    #expect(try signCandidates(markY: 12).isEmpty)
    #expect(try signCandidates(dashWidth: 17).isEmpty)
    #expect(try signCandidates(dashHeight: 5).isEmpty)
    #expect(try signCandidates(gap: 8).isEmpty)
    #expect(try signCandidates(references: 2).isEmpty)
}

@Test func anotherReadingMustConfirmTheMinusWithExactlyTheSameDigitsAndPosition() {
    let source = Fragment(text: "2.0", box: CGRect(x: 0.53, y: 0.32, width: 0.09, height: 0.04))
    let reading = Fragment(text: "-2.0", box: CGRect(x: 0.51, y: 0.321, width: 0.11, height: 0.04))
    #expect(GridScan.confirmsMinus(source, in: [reading]))
    #expect(!GridScan.confirmsMinus(source, in: []))
    #expect(!GridScan.confirmsMinus(source, in: [source, reading]))
    #expect(!GridScan.confirmsMinus(source, in: [Fragment(text: "-2.8", box: reading.box)]))
    #expect(!GridScan.confirmsMinus(source, in: [Fragment(text: "+2.0", box: reading.box)]))
    #expect(!GridScan.confirmsMinus(source, in: [Fragment(text: "-2.0", box: reading.box.offsetBy(dx: 0, dy: 0.016))]))
}
