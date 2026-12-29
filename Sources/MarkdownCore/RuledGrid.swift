import CoreGraphics
import Foundation
import Vision

/// Vision sometimes reads an entire column of one-character cells as a
/// vertical word. In dense ruled tables we can also show it the same ink
/// with shorter horizontal gaps and more space between baselines.
struct RuledGrid {
    struct Band {
        let page: Range<Int>
        let sheet: Range<Int>
        let complete: Bool
        var ink: [ClosedRange<CGFloat>] = []
    }

    let image: CGImage
    let height: Int
    let columns: [CGFloat]
    let bands: [Band]

    private static func runs(_ pixels: [Int], step: Int) -> [Range<Int>] {
        var result: [Range<Int>] = []
        guard var start = pixels.first else { return [] }
        var end = start
        for x in pixels.dropFirst() {
            if x - end > step {
                result.append(start..<(end + 1))
                start = x
            }
            end = x
        }
        result.append(start..<(end + 1))
        return result
    }

    static func prepare(_ image: CGImage) throws -> RuledGrid? {
        let w = image.width, h = image.height
        guard w * h <= 10_000_000 else { return nil }
        let gray = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { throw ConversionError("Couldn’t read the grid.") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var histogram = [Int](repeating: 0, count: w)
        for y in 0..<h {
            let row = pixels.advanced(by: y * w)
            for x in 0..<w where row[x] < 170 { histogram[x] += 1 }
        }
        let guides = runs((0..<w).filter { histogram[$0] * 100 > h * 46 }, step: 2)
        // Require long, thin, regularly separated dividers after a wide
        // label column. Keep prose, borderless tables and charts untouched.
        guard (5...24).contains(guides.count), guides[0].lowerBound > w / 8,
              guides.last!.upperBound < w * 96 / 100,
              guides.allSatisfy({ $0.count <= w / 160 }) else { return nil }
        let spacing = zip(guides, guides.dropFirst()).map { $1.lowerBound - $0.lowerBound }
        guard let gap = spacing.min(), gap > w / 44, spacing.max()! < 2 * gap else { return nil }

        let space = max(5, w / 200)
        var rows: [Int] = []
        for y in 0..<h {
            let row = pixels.advanced(by: y * w)
            for rule in guides {
                for x in (rule.lowerBound - 1)...rule.upperBound { row[x] = 255 }
            }
            var ink = 0
            for x in 0..<w where row[x] < 164 { ink += 1 }
            if ink > space { rows.append(y) }
        }
        let lines = runs(rows, step: max(2, w / 900))
        guard (12...180).contains(lines.count) else { return nil }
        let margin = max(2, w / 450)
        let pad = max(3, w / 360)
        let bands = lines.map { max(0, $0.lowerBound - margin)..<min(h, $0.upperBound + margin + 1) }
        let total = bands.reduce(0) { $0 + $1.count + 2 * pad }
        guard total <= 4800, w * total <= 12_000_000 else { return nil }
        guard let canvas = CGContext(data: nil, width: w, height: total, bitsPerComponent: 8,
                                     bytesPerRow: w, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let destination = canvas.data else { throw ConversionError("Couldn’t prepare the grid.") }
        destination.initializeMemory(as: UInt8.self, repeating: 255, count: w * total)
        let starts = guides.map(\.lowerBound) + [min(w, guides.last!.lowerBound + gap)]
        var mapped: [Band] = []
        var top = 0
        for (index, band) in bands.enumerated() {
            try Task.checkCancellation()
            var ink = [Bool](repeating: false, count: w)
            for y in band {
                let row = pixels.advanced(by: y * w)
                for x in 0..<w where row[x] < 170 { ink[x] = true }
            }
            let groups = runs(ink.indices.filter { ink[$0] }, step: max(2, w / 600))
            guard let first = groups.first else { continue }
            let spans: [ClosedRange<CGFloat>] = zip(starts, starts.dropFirst()).compactMap { left, right in
                let cell = ink[left..<right]
                guard let start = cell.firstIndex(of: true), let end = cell.lastIndex(of: true) else { return nil }
                return (CGFloat(start) / CGFloat(w))...(CGFloat(end + 1) / CGFloat(w))
            }
            let complete = first.lowerBound < starts[0] && lines[index].count < h / 38
                && spans.count == starts.count - 1
            let output = (top + pad)..<(top + pad + band.count)
            mapped.append(Band(page: lines[index], sheet: output, complete: complete, ink: spans))
            var x = first.lowerBound, last = first.lowerBound
            for group in groups {
                x += min(group.lowerBound - last, space)
                for (offset, y) in band.enumerated() {
                    let source = pixels.advanced(by: y * w + group.lowerBound)
                    let target = destination.advanced(by: (output.lowerBound + offset) * w + x)
                    target.copyMemory(from: source, byteCount: group.count)
                }
                x += group.count
                last = group.upperBound
            }
            top = output.upperBound + pad
        }
        guard mapped.filter(\.complete).count >= 5, let sheet = canvas.makeImage() else { return nil }
        return RuledGrid(image: sheet, height: h, columns: starts.map { CGFloat($0) / CGFloat(w) }, bands: mapped)
    }

    func read(alongside original: [Fragment]) async throws -> [Fragment] {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.automaticallyDetectLanguage = true
        request.textRecognitionOptions.minimumTextHeightFraction = 0.01
        let observations = try await request.perform(on: image)
        let lines = observations.flatMap { $0.document.text.lines }.compactMap { line -> Fragment? in
            guard let text = line.topCandidates(1).first?.string else { return nil }
            return Fragment(text: text, box: line.boundingBox.cgRect)
        }
        try Task.checkCancellation()
        return merge(lines: lines, original: original)
    }

    func merge(lines: [Fragment], original: [Fragment]) -> [Fragment] {
        var removed: Set<Int> = []
        var unresolved: Set<Int> = []
        var recovered: [Int: Int] = [:]
        var valid: [Fragment] = []
        let n = columns.count - 1
        for band in bands where band.complete {
            let observations = lines.filter {
                band.sheet.contains(Int((1 - $0.middle.y) * CGFloat(image.height)))
            }.sorted { $0.box.minX < $1.box.minX }
            // Only consider a complete, explicitly recognised row. Never
            // fill in a marker based on the rows above or below it.
            var parts = observations.flatMap { $0.text.split(whereSeparator: \.isWhitespace).map(String.init) }
            // A run of adjacent identical marks can lose its spaces. Only
            // separate characters we actually read, with a matching single
            // mark on the line and one narrow ink span per occupied cell.
            let split = Self.separateMarks(&parts, on: band, width: image.width, columns: n)
            guard parts.count > n else { continue }
            let values = Array(parts.suffix(n)).map(Layout.numericSign)
            guard values.allSatisfy({ $0.count == 1 || Self.number($0) }),
                  values.filter(Self.number).count * 2 >= n else { continue }
            let label = parts.dropLast(n).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " .·•"))
            guard label.contains(where: \.isLetter), label.count <= 60 else { continue }

            let y = 1 - CGFloat(band.page.upperBound) / CGFloat(height)
            let h = CGFloat(band.page.count) / CGFloat(height)
            let left = observations[0].box.minX
            let indices = original.indices.filter {
                let f = original[$0]
                return f.middle.x >= left && f.middle.x <= columns[n] &&
                    abs(f.middle.y - (y + h / 2)) <= 0.74 * h && f.box.height < 2.2 * h
            }
            // Preserve the original reading if a clearly placed number
            // disagrees. At least three printed values must corroborate it.
            var matching: Set<Int> = []
            var conflict = false
            for i in indices {
                let cell = original[i]
                guard let col = columns.lastIndex(where: { $0 < cell.middle.x }), col < n else { continue }
                if Self.number(cell.text) {
                    if values[col] == cell.text { matching.insert(col) } else { conflict = true }
                } else if cell.text.count == 1, Self.marker(cell.text) != Self.marker(values[col]) {
                    conflict = true
                }
            }
            guard matching.count >= 3, !conflict, left < columns[0] else { continue }
            removed.formUnion(indices)
            let box = CGRect(x: left, y: y, width: columns[0] - left, height: h)
            recovered[band.page.lowerBound] = valid.count
            valid.append(Fragment(text: label, box: box, ruledLabel: true, checkFigure: split))
            for (i, text) in values.enumerated() {
                let rect = CGRect(x: columns[i], y: y, width: columns[i + 1] - columns[i], height: h)
                valid.append(Fragment(text: text, box: rect))
            }
        }
        // A vertical word can span several rows. Its centre may be in a
        // gap. Suppress it only inside a single data column where all the
        // underlying rows have already been read successfully.
        for i in original.indices where !removed.contains(i) {
            let box = original[i].box
            guard box.height > box.width, let column = columns.lastIndex(where: { $0 <= box.midX }),
                  column < n else { continue }
            let width = columns[column + 1] - columns[column]
            guard box.minX >= columns[column] - width * 0.1,
                  box.maxX <= columns[column + 1] + width * 0.1 else { continue }
            let rows = bands.filter { band in
                let center = 1 - CGFloat(band.page.lowerBound + band.page.upperBound) / (2 * CGFloat(height))
                return box.minY <= center && center <= box.maxY
            }
            let labels = rows.compactMap { recovered[$0.page.lowerBound] }
            guard rows.count >= 2 else { continue }
            guard labels.count == rows.count else {
                if !labels.isEmpty { unresolved.insert(i) }
                continue
            }
            let cells = labels.map { valid[$0 + 1 + column].text }
            if Self.marker(cells.joined()) == Self.marker(original[i].text) {
                removed.insert(i)
            } else if original[i].text.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace }),
                      original[i].text.allSatisfy(\.isNumber) || (rows.count >= 3 && box.height > 2 * box.width),
                      cells.allSatisfy({ $0.allSatisfy(\.isNumber) }),
                      rows.allSatisfy({ band in
                          guard band.ink.indices.contains(column) else { return false }
                          let ink = band.ink[column]
                          let width = ink.upperBound - ink.lowerBound
                          let overlap = min(box.maxX, ink.upperBound) - max(box.minX, ink.lowerBound)
                          return overlap >= 0.8 * width && overlap >= 0.3 * box.width
                      }) {
                // A vertical reading of stacked digits conflicts with
                // independently recovered horizontal numbers occupying the
                // very same pixels. Keep the rows and flag the page.
                removed.insert(i)
                for label in labels { valid[label].checkFigure = true }
            } else {
                unresolved.insert(i)
            }
        }
        let kept = original.indices.filter { !removed.contains($0) }.map { i in
            var line = original[i]
            if unresolved.contains(i) { line.checkFigure = true }
            return line
        }
        return kept + valid
    }

    private static func separateMarks(_ parts: inout [String], on band: Band, width: Int, columns: Int) -> Bool {
        guard band.ink.count == columns else { return false }
        var result: [String] = []
        var remaining = columns, consumed = 0, split = false
        for token in parts.reversed() where remaining > 0 {
            consumed += 1
            if token.count == 1 || number(token) {
                result.append(token)
                remaining -= 1
            } else {
                guard let first = token.first, first.isLetter, token.count <= remaining,
                      token.allSatisfy({ $0 == first }), parts.contains(String(first)) else { return false }
                let start = remaining - token.count
                guard band.ink[start..<remaining].allSatisfy({
                    ($0.upperBound - $0.lowerBound) * CGFloat(width) <= 1.3 * CGFloat(band.page.count)
                }) else { return false }
                result += token.map(String.init)
                remaining = start
                split = true
            }
        }
        guard split, remaining == 0 else { return false }
        // Consume exactly the same characters, changing only whitespace.
        parts.removeLast(consumed)
        parts += result.reversed()
        return true
    }

    /// Strictly for comparing duplicate observations. Emit the original glyph.
    private static func marker(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }.replacingOccurrences(of: "×", with: "x")
    }

    private static func number(_ text: String) -> Bool {
        text.contains(where: \.isNumber) && text.allSatisfy { $0.isNumber || ".,%+−-".contains($0) }
    }
}
