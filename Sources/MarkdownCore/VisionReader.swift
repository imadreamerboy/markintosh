import CoreGraphics
import CoreImage
import Foundation
import Vision

enum VisionReader {
    private typealias Container = DocumentObservation.Container

    /// Only for the two bitmap formats produced by the PDF renderer.
    /// Keeping Vision's input as bitmap data avoids accumulating hundreds
    /// of mapped image surfaces over the course of a long scan.
    static func pdfImage(_ image: CGImage) throws -> CIImage {
        let invalid = ConversionError("Couldn’t prepare this PDF page for Vision.")
        guard image.bitsPerComponent == 8, let space = image.colorSpace else { throw invalid }
        let format: CIFormat
        switch image.bitsPerPixel {
        case 8 where space.model == .monochrome && image.alphaInfo == .none:
            format = .L8
        case 32 where space.model == .rgb && image.alphaInfo == .noneSkipLast
            && image.bitmapInfo.contains(.byteOrder32Big):
            format = .RGBX8
        default: throw invalid
        }
        guard let data = image.dataProvider?.data,
              CFDataGetLength(data) >= image.bytesPerRow * image.height else { throw invalid }
        return CIImage(bitmapData: data as Data, bytesPerRow: image.bytesPerRow,
                       size: CGSize(width: image.width, height: image.height),
                       format: format, colorSpace: space)
    }

    static func read(_ image: CGImage, style: GridScan.Style, embedded: [Fragment],
                     region: CGRect, pdfBitmap: Bool = false) async throws -> [Fragment] {
        let place = CGAffineTransform(scaleX: region.width, y: region.height)
            .concatenating(CGAffineTransform(translationX: region.minX, y: region.minY))
        if style.tiled {
            let rows = try await GridScan.read(image, style: style).map { line in
                var placed = line
                placed.box = line.box.applying(place)
                return placed
            }
            return embedded + rows.filter { line in
                !embedded.contains(where: { $0.box.contains(line.middle) })
            }
        }
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.automaticallyDetectLanguage = true
        request.textRecognitionOptions.minimumTextHeightFraction = 0.01
        let observations: [DocumentObservation]
        if pdfBitmap {
            let bitmap = try autoreleasepool { try pdfImage(image) }
            observations = try await request.perform(on: bitmap)
        } else {
            observations = try await request.perform(on: image)
        }
        try Task.checkCancellation()
        var fragments = embedded
        var inspectedGaps = false
        for observation in observations {
            let document = observation.document
            let lines = document.text.lines.compactMap { observation -> Fragment? in
                guard let text = observation.topCandidates(1).first?.string else { return nil }
                return Fragment(text: text, box: observation.boundingBox.cgRect)
            }
            guard document.tables.count <= 500 else { throw Limits.tooLarge }
            var tables: [Fragment] = []
            for candidate in document.tables {
                if let result = try await table(candidate, lines: lines, image: image, style: style,
                                                inspectedGaps: &inspectedGaps), !result.text.trimmed.isEmpty {
                    tables.append(Fragment(text: result.text, box: result.box.applying(place), table: true))
                }
            }
            let paragraphs = document.paragraphs
            // Vision returns the same text through both its paragraph and
            // table APIs. Suppress only the paragraphs physically in a table.
            guard paragraphs.count <= 20_000 else { throw Limits.tooLarge }
            let retained = tables.filter { table in
                !embedded.contains { table.box.contains($0.middle) }
            }
            fragments += retained
            for paragraph in paragraphs {
                let box = paragraph.boundingRegion.normalizedPath.boundingBox.applying(place)
                let block = Fragment(text: paragraph.transcript.singleLine, box: box)
                if retained.contains(where: { $0.box.contains(block.middle) }) { continue }
                if embedded.contains(where: { $0.box.insetBy(dx: -0.003, dy: -0.003).contains(block.middle) }) {
                    continue
                }
                fragments.append(block)
            }
            if paragraphs.isEmpty && tables.isEmpty && !document.text.transcript.trimmed.isEmpty {
                fragments.append(Fragment(text: document.text.transcript.trimmed,
                                          box: document.text.boundingRegion.normalizedPath.boundingBox.applying(place)))
            }
        }
        return fragments
    }

    private static func table(_ table: Container.Table, lines: [Fragment], image: CGImage,
                              style: GridScan.Style, inspectedGaps: inout Bool) async throws -> Fragment? {
        let width = table.columns.count
        let rows = table.rows
        guard width >= 2, rows.count >= 2 else { return nil }
        guard width <= 256, rows.count <= 100_000 / width else { throw Limits.tooLarge }
        var matrix: [[String]] = []
        for (index, row) in rows.enumerated() {
            var cells = [String](repeating: "", count: width)
            for cell in row where cell.rowRange.lowerBound == index {
                let first = cell.columnRange.lowerBound
                guard first >= 0, cell.columnRange.upperBound < width, cells[first].isEmpty else {
                    throw ConversionError("Vision returned overlapping table cells. Check the original page.")
                }
                cells[first] = Layout.numericSign(cell.content.text.transcript)
            }
            matrix.append(cells)
        }
        let box = table.boundingRegion.normalizedPath.boundingBox
        // A falsely detected empty column would otherwise turn continuous
        // text into a two-column table with no content on one side.
        if width == 2, (0..<2).contains(where: { column in matrix.allSatisfy { $0[column].isEmpty } }) {
            let body = matrix.map { $0.joined().trimmed }.filter { !$0.isEmpty }
            return Fragment(text: body.joined(separator: "\n\n"), box: box, table: true)
        }
        let local = lines.filter { box.contains($0.middle) }
        if matrix.contains(where: { $0.contains(where: { $0.isEmpty || $0.contains("\n") }) }),
           let aligned = TableGeometry.aligned(local), TableGeometry.preservesCells(matrix, in: aligned) {
            matrix = aligned
            if !inspectedGaps, let width = aligned.first?.count, (3...16).contains(width), aligned.count >= 5 {
                let gaps = aligned.indices.dropFirst().filter { aligned[$0].filter(\.isEmpty).count == 1 }
                if !gaps.isEmpty {
                    inspectedGaps = true
                    // A tiny value may be missed when the whole sheet is
                    // reduced to Vision's input size. Inspect at most two
                    // relevant tiles with the same reader and source pixels.
                    var regions: [CGRect] = []
                    for row in gaps {
                        guard let column = aligned[row].firstIndex(of: "") else { continue }
                        let x = box.minX + box.width * (CGFloat(column) + 0.5) / CGFloat(width)
                        let y = 1 - box.maxY + box.height * (CGFloat(row) + 0.5) / CGFloat(aligned.count)
                        let split = style == .smallPrint
                        let region = CGRect(x: split && x >= 0.5 ? 0.5 : 0, y: y >= 0.5 ? 0.5 : 0,
                                            width: split ? 0.5 : 1, height: 0.5)
                        if !regions.contains(region) { regions.append(region) }
                        if regions.count == 2 { break }
                    }
                    var additional: [Fragment] = []
                    for region in regions {
                        try Task.checkCancellation()
                        let words = try await GridScan.recognise(image, region: region,
                                                                 minimumHeight: style == .smallPrint ? 0.02 : nil)
                        additional += words.filter { box.contains($0.middle) }
                    }
                    matrix = TableGeometry.fillingBlanks(matrix, lines: local, additional: additional)
                }
            }
        }
        if let columns = TableGeometry.columnsOfProse(matrix) {
            return Fragment(text: columns, box: box, table: true)
        }
        return try Fragment(text: Markdown.table(matrix), box: box, table: true)
    }
}
