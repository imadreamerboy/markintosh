import PDFKit

struct PDFPageText {
    let source: PDFPage
    let reference: CGPDFPage
    let size: CGSize
    let transform: CGAffineTransform

    init(_ page: PDFPage) throws {
        guard let pdf = page.pageRef else { throw ConversionError("Couldn’t open this PDF page.") }
        source = page
        reference = pdf
        let box = pdf.getBoxRect(.cropBox)
        let rotated = Int(pdf.rotationAngle) % 180 != 0
        let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            throw ConversionError("The PDF page size is invalid.")
        }
        self.size = size
        transform = pdf.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                            rotate: 0, preserveAspectRatio: true)
            .concatenating(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height))
    }

    /// Only value types cross the boundary between the independent text
    /// readers and the serial renderer. Do not retain a PDFPage here.
    struct Plan: Sendable {
        let text: [Fragment]
        let region: CGRect?
        let scale: CGFloat
    }

    func plan(reading: PDFReading = .automatic) throws -> Plan {
        // A searchable scan can carry an incorrect or stale text layer.
        // Only the explicit full-page option ignores it. Keep the graphics
        // checks and scale limits for this route too.
        let text = reading == .vision ? [] : try selectedText()
        let artwork = try PDFArtwork.inspect(reference, transform: transform, embedded: text)
        let region = artwork.region
        // A page rotation can turn ordinary horizontal paragraphs into
        // vertical strips. Read them in their own writing coordinates.
        if region == nil, Int(reference.rotationAngle) % 180 != 0,
           text.filter({ $0.box.height > $0.box.width }).count * 2 > text.count {
            let crop = reference.getBoxRect(.cropBox)
            let upright = transform.inverted()
                .concatenating(CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
                .concatenating(CGAffineTransform(scaleX: 1 / crop.width, y: 1 / crop.height))
            return Plan(text: text.map { Fragment(text: $0.text, box: $0.box.applying(upright)) },
                        region: nil, scale: 3)
        }
        return Plan(text: text, region: region, scale: artwork.scale(for: size))
    }

    func read(using prepared: Plan? = nil) throws -> PageContent {
        let work = try prepared ?? plan()
        guard let region = work.region else { return PageContent(text: work.text) }
        return try PageContent(text: work.text, image: render(region, scaleLimit: work.scale), region: region)
    }

    func render(_ region: CGRect, scaleLimit: CGFloat = 3) throws -> CGImage {
        let scale = min(scaleLimit, 3600 / max(size.width, size.height))
        let width = max(1, Int((size.width * region.width * scale).rounded()))
        let height = max(1, Int((size.height * region.height * scale).rounded()))
        return try PageReader.whitePaper(width, height, compact: true) { context in
            context.scaleBy(x: CGFloat(width) / region.width, y: CGFloat(height) / region.height)
            context.translateBy(x: -region.minX, y: -region.minY)
            context.concatenate(transform)
            context.drawPDFPage(reference)
        }
    }

    private func selectedText() throws -> [Fragment] {
        let count = source.numberOfCharacters
        guard count <= 100_000 else { throw Limits.tooLarge }
        guard count > 0, let selection = source.selection(for: NSRange(location: 0, length: count)) else {
            return []
        }
        var result: [Fragment] = []
        for line in selection.selectionsByLine() {
            try Task.checkCancellation()
            guard let raw = line.string, !raw.trimmed.isEmpty else { continue }
            let bounds = line.bounds(for: source)
            let box = bounds.applying(transform)
            guard !box.isEmpty, box.intersects(PageContent.full) else { continue }
            if !PageContent.full.contains(box) {
                try appendVisibleRuns(line, to: &result)
                continue
            }
            // PDFKit can concatenate an entire table row, leaving a single
            // wide space at each tab stop. Restore those physical gaps.
            let lineText = raw as NSString
            var cursor = 0
            var left = bounds.minX
            if line.numberOfTextRanges(on: source) == 1, bounds.width > 3 * bounds.height {
                let range = line.range(at: 0, on: source)
                for i in 0..<lineText.length where lineText.character(at: i) == 32 {
                    // PDFKit characterBounds omits synthetic line breaks from
                    // its index. Selection ranges use the actual UTF-16 string.
                    guard i < range.length,
                          let space = source.selection(for: NSRange(location: range.location + i, length: 1))?
                            .bounds(for: source), space.width > max(8, bounds.height * 1.1),
                          space.minX > left, space.maxX < bounds.maxX else { continue }
                    let value = lineText.substring(with: NSRange(location: cursor, length: i - cursor)).trimmed
                    if !value.isEmpty {
                        let frame = CGRect(x: left, y: bounds.minY, width: space.minX - left, height: bounds.height)
                        result.append(Fragment(text: value, box: frame.applying(transform)))
                    }
                    left = space.maxX
                    cursor = i + 1
                }
            }
            let text = lineText.substring(from: cursor).trimmed
            if !text.isEmpty {
                let frame = CGRect(x: left, y: bounds.minY, width: bounds.maxX - left, height: bounds.height)
                result.append(Fragment(text: text, box: frame.applying(transform)))
            }
        }
        return result
    }

    /// Only boundary lines need glyph checks. PDFKit can return a character
    /// when just a sliver of it intersects the crop. Selection offsets are
    /// UTF-16, including synthetic line breaks.
    private func appendVisibleRuns(_ line: PDFSelection, to result: inout [Fragment]) throws {
        for i in 0..<line.numberOfTextRanges(on: source) {
            let range = line.range(at: i, on: source)
            guard range.location != NSNotFound, range.length <= 100_000,
                  let selection = source.selection(for: range), let value = selection.string else { continue }
            var run = "", bounds = CGRect.null
            func flush() {
                if !run.trimmed.isEmpty { result.append(Fragment(text: run.trimmed, box: bounds)) }
                run = ""
                bounds = .null
            }
            var offset = 0
            for character in value {
                try Task.checkCancellation()
                let length = character.utf16.count
                guard offset + length <= range.length else { break }
                let span = NSRange(location: range.location + offset, length: length)
                offset += length
                guard let glyph = source.selection(for: span)?.bounds(for: source).applying(transform),
                      !glyph.isEmpty, PageContent.full.contains(CGPoint(x: glyph.midX, y: glyph.midY)) else {
                    flush()
                    continue
                }
                run.append(character)
                bounds = bounds.union(glyph.intersection(PageContent.full))
            }
            flush()
        }
    }
}
