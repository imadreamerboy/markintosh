import CoreText
import Foundation
import PDFKit
import Testing
@testable import MarkdownCore

private func paper(at file: URL, image: CGRect?) throws {
    var box = CGRect(x: 0, y: 0, width: 540, height: 680)
    let context = try #require(CGContext(file as CFURL, mediaBox: &box, nil))
    func write(_ value: String, _ x: Int, _ y: Int) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        let text = NSAttributedString(string: value, attributes: [.font: font])
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
    }
    context.beginPDFPage(nil)
    if let image {
        write("Appendix", 40, 630)
        let scan = try PageReader.whitePaper(600, 440) { ctx in
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            for y in stride(from: 40, to: 400, by: 52) {
                ctx.fill(CGRect(x: 24, y: y, width: 360, height: 12))
            }
        }
        context.draw(scan, in: image)
    } else {
        for (i, row) in [["Site", "Depth", "Change"],["Beach", "3.75", "-8%"],["Cove", "1.25", "+6%"]].enumerated() {
            for (j, cell) in row.enumerated() { write(cell, 32 + j * 148, 580 - i * 36) }
        }
    }
    context.endPDFPage()
    context.closePDF()
}

@Test func embeddedHeadingDoesNotHideTheScannedBody() throws {
    try inScratch { root in
        let file = root.appendingPathComponent("Mix.pdf")
        try paper(at: file, image: CGRect(x: 0, y: 20, width: 540, height: 545))
        let pdf = try #require(PDFDocument(url: file))
        let page = try PDFPageText(#require(pdf.page(at: 0))).read()
        #expect(page.text.first?.text == "Appendix")
        #expect(page.image != nil)
    }
}

@Test func smallLogosDoNotTriggerWholePageOCR() throws {
    try inScratch { root in
        let file = root.appendingPathComponent("Logo.pdf")
        try paper(at: file, image: CGRect(x: 420, y: 615, width: 50, height: 35))
        let pdf = try #require(PDFDocument(url: file))
        let page = try PDFPageText(#require(pdf.page(at: 0))).read()
        #expect(page.image == nil)
    }
}

@Test func digitalTableKeepsColumnsBeyondTheFirstLine() throws {
    try inScratch { root in
        let file = root.appendingPathComponent("Numbers.pdf")
        try paper(at: file, image: nil)
        let pdf = try #require(PDFDocument(url: file))
        let page = try PDFPageText(#require(pdf.page(at: 0))).read()
        #expect(page.image == nil)
        let rows = try Layout.markdown(page.text).split(separator: "\n").map {
            $0.split(separator: "|").map { String($0).trimmed }
        }
        #expect(rows.first == ["Site", "Depth", "Change"])
        #expect(rows.last == ["Cove", "1.25", "+6%"])
    }
}

@Test func pagesWaitForTheirPredecessorsAndUseEditorOffsets() throws {
    var result = PageAssembly()
    try result.insert("Last ✨", at: 3)
    try result.insert("", at: 1)
    #expect(result.offsets.isEmpty)
    #expect(result.blocks.text.isEmpty)
    try result.insert("First 🌊", at: 0)
    #expect(result.blocks.text == "First 🌊")
    #expect(result.empty == [2])
    try result.insert("Dritte Seite", at: 2)
    #expect(result.blocks.text == "First 🌊\n\nDritte Seite\n\nLast ✨")
    #expect(result.offsets == [0, "First 🌊".utf16.count, "First 🌊\n\n".utf16.count,
                               "First 🌊\n\nDritte Seite\n\n".utf16.count])
}

@Test func firstEmptyPageDoesNotAddASpuriousSeparator() throws {
    var result = PageAssembly()
    try result.insert("Report", at: 1)
    try result.insert("", at: 0)
    #expect(result.blocks.text == "Report")
    #expect(result.offsets == [0, 0])
    #expect(result.empty == [1])
}

@Test func recognisedInsertKeepsPageCoordinatesAndOmitsSurroundingText() throws {
    try inScratch { root in
        let file = root.appendingPathComponent("Cartography.pdf")
        let insert = CGRect(x: 86, y: 120, width: 290, height: 282)
        try paper(at: file, image: insert)
        let pdf = try #require(PDFDocument(url: file))
        let page = try PDFPageText(#require(pdf.page(at: 0))).read()
        let image = try #require(page.image)
        #expect(image.width < 950 && image.height < 920)
        #expect(page.region.contains(CGPoint(x: insert.midX / 540, y: insert.midY / 680)))
        #expect(page.region.minY < insert.minY / 680 && page.region.maxY > insert.maxY / 680)
        #expect(!page.region.contains(try #require(page.text.first?.middle)))
    }
}

@Test func multipleInsertsRemainInTheSameCrop() throws {
    try inScratch { root in
        let file = root.appendingPathComponent("Two images.pdf")
        var box = CGRect(x: 0, y: 0, width: 540, height: 680)
        let context = try #require(CGContext(file as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        let title = NSAttributedString(string: "Survey results", attributes: [.font: font])
        context.textPosition = CGPoint(x: 24, y: 650)
        CTLineDraw(CTLineCreateWithAttributedString(title), context)
        let photo = try PageReader.whitePaper(64, 64) { canvas in
            canvas.setFillColor(CGColor(gray: 0, alpha: 1))
            canvas.fill(CGRect(x: 4, y: 4, width: 52, height: 52))
        }
        // The first image alone meets the scan threshold.
        context.draw(photo, in: CGRect(x: 50, y: 340, width: 350, height: 225))
        context.draw(photo, in: CGRect(x: 100, y: 90, width: 210, height: 167))
        context.endPDFPage()
        context.closePDF()
        let pdf = try #require(PDFDocument(url: file))
        let page = try PDFPageText(#require(pdf.page(at: 0))).read()
        #expect(page.region.minY < 90.0 / 680)
        #expect(page.region.maxY > 565.0 / 680)
        #expect(page.region != PageContent.full)
        #expect(page.text.first?.text == "Survey results")
    }
}

private actor ProgressLog {
    private(set) var progress: [PageProgress] = []
    func append(_ step: PageProgress) { progress.append(step) }
}

@Test func progressProvidesOneEarlyExcerptAndEditableRanges() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("Report.pdf")
    var box = CGRect(x: 0, y: 0, width: 540, height: 680)
    let context = try #require(CGContext(file as CFURL, mediaBox: &box, nil))
    let titles = ["Survey A", "Survey B", "Survey C"]
    for title in titles {
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        let line = NSAttributedString(string: title, attributes: [.font: font])
        context.textPosition = CGPoint(x: 24, y: 650)
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
        context.endPDFPage()
    }
    context.closePDF()
    let record = ProgressLog()
    let output = try await Converter.convert(.file(file)) { await record.append($0) }
    let progress = await record.progress
    #expect(progress.map(\.current) == [1, 2, 3])
    // The converter first reports page 1 before reading any text. As
    // soon as it starts page 2, the first excerpt must already be there.
    #expect(progress.map(\.firstText) == [nil, "Survey A", nil])
    let strings = try output.pageRanges.map { range in
        let indices = try #require(Range(range, in: output.markdown), "Invalid page range \(range)")
        return String(output.markdown[indices])
    }
    #expect(strings == titles)
    #expect(output.recognisedPages == 0 && output.reviewPages.isEmpty)
    await #expect(throws: ConversionError.self) { try await Converter.readPage(output, index: 3) }
    let next = dir.appendingPathComponent("New.pdf")
    try paper(at: next, image: nil)
    try Data(contentsOf: next).write(to: file, options: .atomic)
    try #require(PDFDocument(url: file)?.page(at: 0)?.string?.contains("Beach") == true)
    do {
        _ = try await Converter.readPage(output, index: 0)
        Issue.record("Read a replacement PDF using the old document")
    } catch let error as ConversionError {
        #expect(error.message.contains("original file has changed"))
    }
}

@Test func missingTableValuesRequireReviewWithoutModifyingText() {
    #expect(PageReader.needsReview("| Row | 2 |  | 8 |\n| Next | 4 | 5 |  |"))
    #expect(!PageReader.needsReview("| Row | 2 |  | 8 |\n| Next | 4 | 5 | 12 |"))
    #expect(PageReader.needsReview("| March | 103 | XXXXXX | 3.2 |"))
    #expect(!PageReader.needsReview("Ordinary text with | punctuation | 7."))
}

@Test func independentReadersKeepHundredsOfPagesInOrder() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("Long.pdf")
    var box = CGRect(x: 0, y: 0, width: 420, height: 650)
    let context = try #require(CGContext(file as CFURL, mediaBox: &box, nil))
    let titles = (1...312).map { "Independent record \($0)" }
    let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
    for title in titles {
        context.beginPDFPage(nil)
        let line = NSAttributedString(string: title, attributes: [.font: font])
        context.textPosition = CGPoint(x: 18, y: 560)
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
        context.endPDFPage()
    }
    context.closePDF()
    let record = ProgressLog()
    let output = try await Converter.convert(.file(file)) { await record.append($0) }
    let progress = await record.progress
    #expect(output.recognisedPages == 0)
    #expect(output.pageRanges.count == titles.count)
    #expect(output.markdown == titles.joined(separator: "\n\n"))
    #expect(progress.map(\.current) == Array(1...titles.count))
    #expect(progress.compactMap(\.firstText) == [titles[0]])
    let slice = try Input.pdfPages("180–199", in: file)
    let selection = try await Converter.convert(slice)
    #expect(try await Converter.pageCount(file) == titles.count)
    #expect(selection.markdown == titles[179..<199].joined(separator: "\n\n"))
    #expect(selection.source.pageNumber(7) == 187)
    #expect(selection.pageRanges.count == 20)
    #expect(selection.source.suggestedName == "Long pp. 180–199.md")
    let last = try await Converter.convert(Input.pdfPages("312", in: file))
    #expect(last.markdown == titles.last)
    #expect(last.source.suggestedName == "Long p. 312.md")
    await #expect(throws: ConversionError.self) { try await Converter.convert(Input.pdfPages("312-313", in: file)) }
    await #expect(throws: ConversionError.self) { try await Converter.readPage(selection, index: 20) }
    let interrupted = Task {
        try await Converter.convert(.file(file)) { step in
            if step.current == 17 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    await #expect(throws: CancellationError.self) { try await interrupted.value }
    // Replace the on-disk file while the old document is open. The next
    // group of readers must reject it before emitting any pages from it.
    let changes = ProgressLog()
    do {
        _ = try await Converter.convert(.file(file)) { step in
            await changes.append(step)
            if step.current == 251 {
                do { try Data("Changed document".utf8).write(to: file, options: .atomic) }
                catch { Issue.record(error) }
            }
        }
        Issue.record("Accepted a different PDF during conversion")
    } catch let error as ConversionError {
        #expect(error.message.contains("file has changed"))
        let lastReported = await changes.progress.last?.current ?? 0
        #expect((257...260).contains(lastReported))
    }
}

@Test func invalidPageRequestsCannotSilentlyConvertTheWholeFile() throws {
    let url = URL(fileURLWithPath: "/file.pdf")
    for value in ["", "-3", "0", "0-4", "3-1", "3,4", "10 -", "9--10", "1-2001", "1-10000000000000000000"] {
        #expect(throws: ConversionError.self) { try Input.pdfPages(value, in: url) }
    }
    #expect(throws: ConversionError.self) { try Input.pdfPages("15", in: url, total: 14) }
    #expect(throws: ConversionError.self) { try Input.pdfPages("1", in: URL(fileURLWithPath: "/text.txt")) }
    #expect(try Input.pdfPages(" 8 — 10 ", in: url).pages == 8...10)
}

@Test func explicitOCRReadsTheVisiblePageEvenWithAnExistingTextLayer() throws {
    try inScratch { root in
        let file = root.appendingPathComponent("Report.pdf")
        try paper(at: file, image: nil)
        let document = try #require(PDFDocument(url: file))
        let page = try PDFPageText(#require(document.page(at: 0)))
        let original = try page.plan()
        #expect(!original.text.isEmpty && original.region == nil)
        let ocr = try Input.pdfPages("1", in: file, reading: .vision)
        #expect(ocr.suggestedName == "Report p. 1 · OCR.md")
        #expect(ocr.name == "Report.pdf · p. 1 · OCR")
        #expect(try Input.pdfPages("1", in: file).reading == .automatic)
        let plan = try page.plan(reading: ocr.reading)
        #expect(plan.text.isEmpty && plan.region == PageContent.full)
        let rendered = try page.read(using: plan)
        #expect(rendered.text.isEmpty && rendered.image?.width == 1_620)
        #expect(try page.plan(reading: .textOnly).text.count == original.text.count)
    }
}

@Test func digitalLabelsDoNotSuppressAnUncoveredScan() throws {
    try inScratch { root in
        let file = root.appendingPathComponent("Body.pdf")
        try paper(at: file, image: CGRect(x: 0, y: 0, width: 540, height: 680))
        let pdf = try #require(PDFDocument(url: file))
        let page = try PDFPageText(#require(pdf.page(at: 0)))
        func needsOCR(_ fragments: [Fragment]) throws -> Bool {
            try PDFArtwork.inspect(page.reference, transform: page.transform, embedded: fragments).region != nil
        }
        let labels = (0..<7).map { i in
            Fragment(text: "Draft", box: CGRect(x: 0.4, y: 0.2 + 0.09 * CGFloat(i), width: 0.08, height: 0.02))
        }
        #expect(try needsOCR(labels))
        let layer = (0..<34).map { i in
            Fragment(text: "Searchable paragraph", box: CGRect(x: 0.1, y: 0.08 + 0.025 * CGFloat(i), width: 0.75, height: 0.019))
        }
        #expect(try !needsOCR(layer))
    }
}

@Test func aLineCrossingThePDFCropKeepsOnlyVisibleCharacters() throws {
    try inScratch { root in
        let file = root.appendingPathComponent("Crop.pdf")
        var box = CGRect(x: 0, y: 0, width: 500, height: 300)
        var crop = CGRect(x: 118, y: 20, width: 88, height: 240)
        let context = try #require(CGContext(file as CFURL, mediaBox: &box, nil))
        context.beginPDFPage([kCGPDFContextCropBox: Data(bytes: &crop, count: MemoryLayout<CGRect>.size)] as CFDictionary)
        let font = CTFontCreateWithName("Courier" as CFString, 20, nil)
        let text = NSAttributedString(string: "PRIVATE__Visible__HIDDEN", attributes: [.font: font])
        context.textPosition = CGPoint(x: 12, y: 180)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        context.endPDFPage()
        context.closePDF()
        let pdf = try #require(PDFDocument(url: file))
        let plan = try PDFPageText(#require(pdf.page(at: 0))).plan()
        #expect(plan.text.map(\.text) == ["Visible"])
        #expect(plan.region == nil)
    }
}

@Test func excessiveGraphicsStateNestingStopsBeforeRendering() throws {
    let instructions = String(repeating: "q ", count: 2_000) + String(repeating: "Q ", count: 2_000)
    let objects = [
        "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 640 480] /Resources << >> /Contents 4 0 R >>",
        "<< /Length \(instructions.utf8.count) >>\nstream\n\(instructions)\nendstream",
    ]
    var bytes = "%PDF-1.4\n"
    var offsets = "0000000000 65535 f \n"
    for (i, object) in objects.enumerated() {
        offsets += String(format: "%010d 00000 n \n", bytes.utf8.count)
        bytes += "\(i + 1) 0 obj\n\(object)\nendobj\n"
    }
    let position = bytes.utf8.count
    bytes += "xref\n0 5\n\(offsets)trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(position)\n%%EOF\n"
    let pdf = try #require(PDFDocument(data: Data(bytes.utf8)))
    let page = try #require(pdf.page(at: 0)?.pageRef)
    #expect(throws: ConversionError.self) { try PDFArtwork.inspect(page, transform: .identity, embedded: []) }
}

@Test func selectableOnlyKeepsAHeadingAndFlagsTheSkippedImage() async throws {
    let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
    defer { try? FileManager.default.removeItem(at: source) }
    try paper(at: source, image: CGRect(x: 0, y: 20, width: 540, height: 545))
    let selected = try Input.pdfPages("1", in: source, reading: .textOnly)
    let doc = try await Converter.convert(selected)
    #expect(doc.markdown == "Appendix")
    #expect(doc.recognisedPages == 0)
    #expect(doc.reviewPages == [0] && doc.notices.first?.contains("Skipped recognition on page 1") == true)
    #expect(doc.notices.count == 1)
    #expect(selected.name.hasSuffix("text only"))
    #expect(selected.suggestedName.hasSuffix("text only.md"))
}

@Test func selectableOnlyDoesNotStartOCRForAnEmptyScan() async throws {
    let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
    defer { try? FileManager.default.removeItem(at: source) }
    var box = CGRect(x: 0, y: 0, width: 540, height: 680)
    let context = try #require(CGContext(source as CFURL, mediaBox: &box, nil))
    context.beginPDFPage(nil)
    let raster = try PageReader.whitePaper(540, 680) { image in
        let line = NSAttributedString(string: "Scanned image", attributes: [
            .font: CTFontCreateWithName("Helvetica" as CFString, 28, nil),
        ])
        image.textPosition = CGPoint(x: 40, y: 460)
        CTLineDraw(CTLineCreateWithAttributedString(line), image)
    }
    context.draw(raster, in: box)
    context.endPDFPage()
    context.closePDF()
    let log = ProgressLog()
    do {
        _ = try await Converter.convert(Input.pdfPages("1", in: source, reading: .textOnly)) { await log.append($0) }
        Issue.record("A scan with no text should have failed")
    } catch let error as ConversionError {
        #expect(error.message.contains("No selectable text"))
    }
    #expect(await log.progress.allSatisfy { !$0.startingVision })
}
