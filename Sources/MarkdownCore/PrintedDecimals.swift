import CoreGraphics
import Foundation

/// A table can contain both "17" and "1.7". Never decide from the other
/// numbers alone. Check the original ink, including the low, isolated point.
/// This pass only runs on Vision observations, never on selectable text.
enum PrintedDecimals {
    private struct Token {
        let index: Int
        let right: CGFloat
        let sign: String
        let body: String
        let places: Int
        let ambiguous: Bool

        init?(_ fragment: Fragment, at index: Int) {
            let text = fragment.text
            guard (2...11).contains(text.utf8.count) else { return nil }
            let compact = text.filter { !$0.isWhitespace }
            let sign = String(compact.prefix(1).filter { "-+−".contains($0) })
            let body = String(compact.dropFirst(sign.count))
            let parts = body.split(separator: ".", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.count <= 2, !parts[0].isEmpty,
                  parts[0] == "O" || parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
                  parts.count < 2 || (!parts[1].isEmpty && (parts[1] == "O" || parts[1].allSatisfy({ $0.isASCII && $0.isNumber }))),
                  body.contains(where: \.isNumber)
            else { return nil }
            self.index = index
            self.right = fragment.box.maxX
            self.sign = sign
            self.body = body
            places = parts.count == 2 ? parts[1].count : 0
            ambiguous = body.contains("O")
        }
    }

    private struct Glyph {
        let left: Int
        let width: Int
        let top: Int
        let bottom: Int
        let samples: [UInt8]
        var height: Int { bottom - top }

        func looksLike(_ reference: Glyph) -> Bool {
            guard abs(width - reference.width) <= 1, abs(height - reference.height) <= 2,
                  height >= 8, samples.count == reference.samples.count else { return false }
            var difference = 0
            for i in samples.indices {
                difference += abs(Int(samples[i]) - Int(reference.samples[i]))
            }
            return difference < samples.count * 26
        }
    }

    static func verify(_ lines: [Fragment], on image: CGImage,
                       possibleMinus: (Int) -> Void = { _ in }) throws -> [Fragment] {
        guard (30...2400).contains(lines.count) else { return lines }
        let tokens = lines.indices.compactMap { Token(lines[$0], at: $0) }
        let decimals = tokens.filter { !$0.ambiguous && (1...4).contains($0.places) }
        let marks = lines.filter { $0.text == ":" }
        let negatives = decimals.filter { $0.sign == "-" }
        guard decimals.count >= 8, negatives.count >= 3 || !marks.isEmpty ||
              tokens.contains(where: { $0.ambiguous || $0.places == 0 })
        else { return lines }
        let w = image.width, h = image.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { throw ConversionError("Couldn’t check the printed numbers.") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        var output = lines
        var cached: [Int: [Glyph]] = [:]
        func ink(_ token: Token) -> [Glyph] {
            if let known = cached[token.index] { return known }
            let glyphs = shapes(lines[token.index].box, data: data, width: w, height: h)
            cached[token.index] = glyphs
            return glyphs
        }
        try withExtendedLifetime(context) {
            for token in tokens where token.ambiguous || token.places == 0 {
                try Task.checkCancellation()
                let column = tokens.filter { abs($0.right - token.right) < 0.011 }
                let peers = column.filter { !$0.ambiguous && $0.places > 0 }
                guard peers.count >= 8, peers.count * 5 >= column.count * 4 else { continue }
                let shapes = ink(token)
                let offset = token.sign.count
                if token.ambiguous {
                    guard token.places > 0, shapes.count == token.body.count + offset else { continue }
                    // Compare with a zero independently read in this column.
                    // Preserve "O" in a part code or a different typeface.
                    let position = token.body.hasPrefix("O") ? 0 : token.body.count - 1
                    let zero = shapes[offset + position]
                    let agrees = peers.contains { other in
                        guard other.places == token.places, other.body.contains("0") else { return false }
                        let reference = ink(other)
                        guard reference.count == other.body.count + other.sign.count else { return false }
                        return other.body.enumerated().contains { index, character in
                            character == "0" && zero.looksLike(reference[other.sign.count + index])
                        }
                    }
                    guard agrees else { continue }
                    output[token.index].text = token.sign + token.body.replacingOccurrences(of: "O", with: "0")
                } else {
                    guard token.body.count >= 2, shapes.count == token.body.count + offset + 1,
                          let dot = decimalPoint(in: shapes, offset: offset) else { continue }
                    let places = shapes.count - dot - 1
                    guard (1...4).contains(places), peers.filter({ $0.places == places }).count * 10 >= peers.count * 9
                    else { continue }
                    output[token.index].text = token.sign + token.body.dropLast(places) + "." + token.body.suffix(places)
                }
                output[token.index].checkFigure = true
            }
            // A narrow dash can sit just outside the recognised box.
            // Collect marks in a decimal column with other printed negatives.
            // Only a second reading of the exact signed value can confirm one.
            if negatives.count >= 3 {
                for token in decimals where token.sign.isEmpty {
                    try Task.checkCancellation()
                    var box = lines[token.index].box
                    let extensionWidth = box.height * CGFloat(h) * 0.65 / CGFloat(w)
                    box.origin.x -= extensionWidth
                    box.size.width += extensionWidth
                    let glyphs = shapes(box, data: data, width: w, height: h)
                    guard let dash = minus(glyphs, count: token.body.count) else { continue }
                    var agreements = 0
                    for example in negatives where abs(example.right - token.right) < 0.011 && example.places == token.places {
                        guard let printed = minus(ink(example), count: example.body.count),
                              abs(printed.width - dash.width) <= 1, abs(printed.height - dash.height) <= 1
                        else { continue }
                        agreements += 1
                        if agreements == 3 {
                            output[token.index].checkFigure = true
                            possibleMinus(token.index)
                            break
                        }
                    }
                }
            }
            if !marks.isEmpty {
                output += try printedMarkers(marks, lines: lines, decimals: decimals,
                                             data: data, width: w, height: h)
            }
        }
        return output
    }

    private static func minus(_ shapes: [Glyph], count: Int) -> Glyph? {
        guard shapes.count == count + 1, count >= 3 else { return nil }
        let mark = shapes[0], digit = shapes[1]
        let gap = digit.left - mark.left - mark.width
        let lift = digit.bottom - mark.bottom
        guard digit.height >= 8, mark.width >= 3, mark.width >= 2 * mark.height,
              mark.width * 4 >= digit.height, mark.width * 3 <= 2 * digit.height,
              lift * 5 >= digit.height, lift * 2 <= digit.height, gap * 3 <= digit.height
        else { return nil }
        return mark
    }

    /// Statistical tables sometimes print a colon for an unavailable value.
    /// Accept only two dots matching an independently recognised colon on
    /// the same page. Keep a truly empty cell empty.
    private static func printedMarkers(_ marks: [Fragment], lines: [Fragment], decimals: [Token],
                                       data: UnsafeMutableRawPointer, width: Int, height: Int) throws -> [Fragment] {
        let references = marks.prefix(24).compactMap { mark -> Glyph? in
            let ink = shapes(mark.box, data: data, width: width, height: height)
            guard ink.count == 1, let glyph = ink.first,
                  glyph.width >= 2, glyph.height >= 2 * glyph.width, glyph.height <= 6 * glyph.width,
                  glyph.samples[32..<48].allSatisfy({ $0 > 150 }) else { return nil }
            return glyph
        }
        guard !references.isEmpty, decimals.count >= 32 else { return [] }

        var columns: [[Token]] = []
        for token in decimals.sorted(by: { $0.right < $1.right }) {
            if let first = columns.last?.first, token.right - first.right < 0.014 {
                columns[columns.count - 1].append(token)
            } else { columns.append([token]) }
        }
        let anchors = columns.filter { $0.count >= 8 }.map { lines[$0[$0.count / 2].index].box }
        guard (4...24).contains(anchors.count) else { return [] }
        let cells = decimals.map { lines[$0.index] }.sorted { $0.middle.y > $1.middle.y }
        let h = cells.map(\.box.height).sorted()[cells.count / 2]
        guard h > 0 else { return [] }
        var additions: [Fragment] = [], top = CGFloat.infinity
        for cell in cells where top - cell.middle.y > h * 0.6 {
            try Task.checkCancellation()
            top = cell.middle.y
            let row = cells.filter { abs($0.middle.y - top) <= h * 0.6 }
            guard row.count >= 3, row.count * 2 >= anchors.count else { continue }
            let y = row[row.count / 2].middle.y
            for anchor in anchors {
                let box = CGRect(x: anchor.maxX - anchor.width, y: y - 0.5 * h,
                                 width: anchor.width * 1.15, height: h)
                guard !lines.contains(where: { $0.box.intersects(box) }) else { continue }
                let ink = shapes(box, data: data, width: width, height: height)
                guard ink.count == 1, let mark = ink.first,
                      references.contains(where: { mark.looksLike($0) }) else { continue }
                additions.append(Fragment(text: ":", box: box, checkFigure: true))
            }
        }
        return additions
    }

    private static func decimalPoint(in glyphs: [Glyph], offset: Int) -> Int? {
        guard let tallest = glyphs.dropFirst(offset).map(\.height).max(), tallest >= 8 else { return nil }
        let small = glyphs.indices.dropFirst(offset).filter { glyphs[$0].height * 2 < tallest }
        guard small.count == 1, let i = small.first, i > offset, i + 1 < glyphs.count else { return nil }
        let mark = glyphs[i]
        guard mark.height >= 2, mark.width >= 2, mark.height * 3 <= tallest,
              mark.width * 2 < tallest, abs(mark.width - mark.height) <= 1,
              abs(mark.bottom - glyphs[i - 1].bottom) <= tallest / 5,
              abs(mark.bottom - glyphs[i + 1].bottom) <= tallest / 5 else { return nil }
        return i
    }

    private static func shapes(_ box: CGRect, data: UnsafeMutableRawPointer, width w: Int, height h: Int) -> [Glyph] {
        let left = max(0, Int((box.minX * CGFloat(w)).rounded()) - 2)
        let right = min(w, Int((box.maxX * CGFloat(w)).rounded()) + 2)
        let top = max(0, Int(((1 - box.maxY) * CGFloat(h)).rounded()) - 1)
        let bottom = min(h, Int(((1 - box.minY) * CGFloat(h)).rounded()) + 1)
        guard left < right, top < bottom, right - left <= 440, bottom - top <= 140 else { return [] }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var glyphs: [Glyph] = []
        var start = left, low = bottom, high = top
        for x in left...right {
            var black = false
            if x < right {
                for y in top..<bottom where pixels[y * w + x] < 151 {
                    low = min(low, y)
                    high = max(high, y + 1)
                    black = true
                }
            }
            if black { continue }
            if start < x && high > low {
                var samples: [UInt8] = []
                samples.reserveCapacity(80)
                for j in 0..<10 {
                    let row = low + (2 * j + 1) * (high - low) / 20
                    for i in 0..<8 {
                        let column = start + (2 * i + 1) * (x - start) / 16
                        samples.append(pixels[row * w + column])
                    }
                }
                glyphs.append(Glyph(left: start, width: x - start, top: low, bottom: high, samples: samples))
                low = bottom
                high = top
            }
            start = x + 1
        }
        return glyphs
    }
}
