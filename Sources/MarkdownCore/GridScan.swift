import CoreGraphics
import Foundation
import Vision

enum GridScan {
    enum Style {
        case ordinary, smallPrint, grid, fineGrid, splitGrid

        var tiled: Bool { self != .ordinary && self != .smallPrint }
    }

    /// Count separated groups of ink on a cheap luminance thumbnail. This
    /// decision precedes OCR. Normal pages only need one Vision request.
    static func style(of image: CGImage) -> Style {
        guard image.height >= 1100, image.width >= 700 else { return .ordinary }
        let width = 768, height = 1024
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return .ordinary }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var groups = 0, dense = 0, wide = 0, start = 0, gutter = 0, centre = 0
        var columns = [Int](repeating: 0, count: width)
        for y in 0..<height {
            let line = pixels.advanced(by: y * width)
            var ink = 0
            for x in 0..<width where line[x] < 145 {
                ink += 1
                columns[x] += 1
                if abs(x - width / 2) <= width / 32 { gutter += 1 }
                if abs(x - width / 2) <= width / 64 { centre += 1 }
            }
            if ink >= 13 && ink < 346 { continue }
            if y - start >= 3 {
                var gaps = 0, last = -1
                for x in 0..<width {
                    for i in start..<y where pixels[i * width + x] < 145 {
                        if last >= 0 && x - last > 18 { gaps += 1 }
                        last = x
                        break
                    }
                }
                if gaps >= 2 { groups += 1 }
                if gaps >= 3 { dense += 1 }
                if gaps >= 7 { wide += 1 }
            }
            start = y + 1
        }
        // Long dividers can join every row into one continuous region. Count
        // narrow lines separately so a fully ruled grid still gets tiled.
        var dividers: [Int] = []
        var previous = -5
        for x in columns.indices where columns[x] * 100 > height * 46 {
            if x - previous > 3 { dividers.append(x) }
            previous = x
        }
        if (5...24).contains(dividers.count), dividers[0] > width / 8,
           zip(dividers, dividers.dropFirst()).allSatisfy({ $1 - $0 > width / 44 }) { return .grid }

        // Two adjacent tables can pack hundreds of cells into relatively
        // few baselines. Use shorter bands when the central strip is clear.
        if dense >= 50 || (wide >= 32 && centre < height / 4) { return .fineGrid }
        if dense >= 22 { return .grid }
        if groups >= 22 && gutter < 10 { return .splitGrid }
        return groups >= 22 ? .smallPrint : .ordinary
    }

    /// Two requests at a time. An overlap gives Vision context at the
    /// edges. Each tile owns only lines whose centre is inside it.
    static func read(_ image: CGImage, style: Style) async throws -> [Fragment] {
        let grid = try style == .grid ? RuledGrid.prepare(image) : nil
        let rows = style == .fineGrid ? 4 : 2
        let columns = style == .splitGrid ? 2 : 1
        let width = 1 / CGFloat(columns), height = 1 / CGFloat(rows)
        var regions: [CGRect] = []
        for row in 0..<rows {
            for column in 0..<columns {
                regions.append(CGRect(x: CGFloat(column) * width, y: CGFloat(row) * height,
                                      width: width, height: height))
            }
        }
        var lines: [Fragment] = []
        for i in stride(from: 0, to: regions.count, by: 2) {
            try Task.checkCancellation()
            let a = regions[i], b = regions[i + 1]
            async let first = recognise(image, region: a)
            async let second = recognise(image, region: b)
            lines += try await first
            lines += try await second
        }
        try Task.checkCancellation()
        if let grid { return try await grid.read(alongside: lines) }
        var signs: [Int] = []
        var verified = try PrintedDecimals.verify(lines, on: image) { signs.append($0) }
        // Only a quarter-page scan can gain context from a half-page read.
        if style == .fineGrid, !signs.isEmpty {
            for y in [CGFloat.zero, 0.5] {
                let area = CGRect(x: 0, y: y, width: 1, height: 0.5)
                let indices = signs.filter { area.contains(CGPoint(x: lines[$0].middle.x, y: 1 - lines[$0].middle.y)) }
                guard !indices.isEmpty else { continue }
                try Task.checkCancellation()
                let observations = try await recognise(image, region: area, minimumHeight: 0.02)
                for i in indices where confirmsMinus(lines[i], in: observations) {
                    verified[i].text = "-" + lines[i].text
                }
            }
        }
        return level(verified)
    }

    static func confirmsMinus(_ value: Fragment, in lines: [Fragment]) -> Bool {
        let box = value.box
        let matches = lines.filter {
            $0.box.contains(value.middle) && box.contains($0.middle) &&
            abs($0.box.midY - box.midY) < box.height / 4 && abs($0.box.maxX - box.maxX) < box.width / 6
        }
        return matches.count == 1 && matches[0].text == "-" + value.text
    }

    static func recognise(_ image: CGImage, region: CGRect, minimumHeight: Float? = nil) async throws -> [Fragment] {
        let scale = CGAffineTransform(scaleX: CGFloat(image.width), y: CGFloat(image.height))
        let rect = region.insetBy(dx: -0.07, dy: -0.025).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixels = rect.applying(scale).integral
        guard let band = image.cropping(to: pixels) else { throw ConversionError("Couldn’t render the table.") }
        let area = pixels.applying(scale.inverted())
        let place = CGAffineTransform(scaleX: area.width, y: area.height)
            .concatenating(CGAffineTransform(translationX: area.minX, y: 1 - area.maxY))
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.automaticallyDetectLanguage = true
        if let minimumHeight {
            request.textRecognitionOptions.minimumTextHeightFraction = minimumHeight
        } else if region.height < 0.5 || region.width < 1 {
            request.textRecognitionOptions.minimumTextHeightFraction = 0.025
        }
        let docs = try await request.perform(on: band)
        var result: [Fragment] = []
        for doc in docs {
            for line in doc.document.text.lines {
                let box = line.boundingBox.cgRect.applying(place)
                guard region.contains(CGPoint(x: box.midX, y: 1 - box.midY)),
                      let text = line.topCandidates(1).first?.string else { continue }
                result.append(Fragment(text: Layout.numericSign(text), box: box))
            }
        }
        return result
    }

    /// Estimate a small camera tilt from how well the text centres share
    /// baselines. Do not assign text to a different row or invent missing cells.
    static func level(_ lines: [Fragment]) -> [Fragment] {
        guard (8...2400).contains(lines.count) else { return lines }
        let height = lines.map(\.box.height).sorted()[lines.count / 2]
        guard height > 0 else { return lines }
        let centres = lines.filter { $0.box.height < 2 * height }.map(\.middle)
        var slope: CGFloat = 0, best = CGFloat.infinity
        for step in -25...25 {
            let trial = CGFloat(step) / 500
            let values = centres.map { $0.y - $0.x * trial }.sorted()
            var start = -CGFloat.infinity, cost = abs(trial)
            for value in values {
                if value - start > 0.62 * height { start = value; cost += 1 }
                else { cost += 0.25 * (value - start) / height }
            }
            if cost < best { best = cost; slope = trial }
        }
        return lines.map { line in
            var frame = line.box
            frame.origin.y = line.box.midY + slope * (0.5 - line.box.midX) - height / 2
            frame.size.height = height
            var result = line
            result.box = frame
            return result
        }
    }
}
