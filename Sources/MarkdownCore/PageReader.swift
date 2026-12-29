import ImageIO
import PDFKit

/// PDFKit and Vision both use a bottom-left origin. An embedded scan has
/// a smaller coordinate system until its observations are placed on the page.
struct PageContent: Sendable {
    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    let text: [Fragment]
    let image: CGImage?
    let region: CGRect

    init(text: [Fragment] = [], image: CGImage? = nil, region: CGRect = full) {
        self.text = text
        self.image = image
        self.region = region
    }
}

enum PageReader {
    private struct Reading: Sendable {
        let index: Int
        let text: String
        let checkFigures: Bool
    }

    /// Only immutable images and text leave the renderer.
    private struct Page: Sendable {
        let content: PageContent
        let style: GridScan.Style

        init(from source: Source, at index: Int, plan: PDFPageText.Plan?) throws {
            content = try autoreleasepool { try source.read(at: index, plan: plan) }
            style = content.image.map(GridScan.style) ?? .ordinary
        }

        func markdown(at index: Int, pdf: Bool) async throws -> Reading {
            try Task.checkCancellation()
            guard let image = content.image else {
                return try Reading(index: index, text: Layout.markdown(content.text), checkFigures: false)
            }
            let lines = try await VisionReader.read(image, style: style, embedded: content.text,
                                                    region: content.region, pdfBitmap: pdf)
            try Task.checkCancellation()
            let markdown = try autoreleasepool { try Layout.markdown(lines) }
            return Reading(index: index, text: markdown, checkFigures: lines.contains(where: \.checkFigure))
        }
    }

    private enum Source {
        case pdf(PDFDocument, Range<Int>)
        case image(CGImageSource)

        init(_ input: Input) throws {
            if let url = input.file, input.isPDF {
                guard let pdf = PDFDocument(url: url), pdf.pageCount > 0 || pdf.isLocked else {
                    throw ConversionError("This PDF is empty or damaged.")
                }
                guard !pdf.isLocked else { throw ConversionError("Unlock the PDF before converting it.") }
                guard pdf.allowsCopying else { throw ConversionError("This PDF does not allow copying.") }
                if let pages = input.pages {
                    guard pages.lowerBound > 0, pages.upperBound <= pdf.pageCount else {
                        throw ConversionError("Choose a page from 1 to \(pdf.pageCount).")
                    }
                    self = .pdf(pdf, (pages.lowerBound - 1)..<pages.upperBound)
                } else {
                    self = .pdf(pdf, 0..<pdf.pageCount)
                }
            } else {
                let image: CGImageSource?
                switch input {
                case .screenshot(let bytes): image = CGImageSourceCreateWithData(bytes as CFData, nil)
                case .file(let url): image = CGImageSourceCreateWithURL(url as CFURL, nil)
                case .section: throw ConversionError("Page selection requires a PDF.")
                }
                guard let image, CGImageSourceGetCount(image) > 0,
                      let type = CGImageSourceGetType(image) as String?, type != "com.adobe.pdf" else {
                    throw ConversionError("Couldn’t read this image. Check the original file.")
                }
                self = .image(image)
            }
        }

        var count: Int {
            switch self {
            case .pdf(_, let pages): pages.count
            case .image(let source): CGImageSourceGetType(source) as String? == "public.tiff"
                ? CGImageSourceGetCount(source) : 1
            }
        }

        func read(at index: Int, plan: PDFPageText.Plan? = nil, fullPage: Bool = false) throws -> PageContent {
            switch self {
            case .pdf:
                let reader = try page(at: index)
                if fullPage {
                    return try PageContent(image: reader.render(PageContent.full, scaleLimit: 4))
                }
                return try reader.read(using: plan)
            case .image(let source):
                let options: [CFString: Any] = [
                    kCGImageSourceThumbnailMaxPixelSize: 4096,
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                ]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                    throw ConversionError("Couldn’t decode image \(index + 1).")
                }
                if [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { return PageContent(image: image) }
                let paper = try whitePaper(image.width, image.height) {
                    $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                }
                return PageContent(image: paper)
            }
        }

        func page(at index: Int) throws -> PDFPageText {
            guard case .pdf(let pdf, let pages) = self, (0..<pages.count).contains(index) else {
                throw ConversionError("This page is outside the selected range.")
            }
            let position = pages.lowerBound + index
            guard let page = pdf.page(at: position) else { throw ConversionError("Couldn’t load page \(position + 1).") }
            return try PDFPageText(page)
        }
    }

    static func pdfCount(_ input: Input) throws -> Int {
        guard input.isPDF else { throw ConversionError("Choose a PDF.") }
        return try Source(input).count
    }

    /// Each worker owns a separate PDFDocument. This avoids concurrent
    /// access to the same PDFKit object, and avoids decoding images ahead
    /// of the scan budget. A short PDF or an image needs no extra readers.
    private actor TextWorker {
        let source: Source
        let reading: PDFReading

        init(_ input: Input) throws {
            source = try Source(input)
            reading = input.reading
        }

        func prepare(_ index: Int) throws -> PDFPageText.Plan {
            try Task.checkCancellation()
            return try autoreleasepool {
                try source.page(at: index).plan(reading: reading)
            }
        }

        static func prepare(_ indices: Range<Int>, with workers: [TextWorker]) async throws -> [Int: PDFPageText.Plan] {
            try await withThrowingTaskGroup(of: (Int, PDFPageText.Plan).self) { tasks in
                for (worker, index) in zip(workers, indices) {
                    tasks.addTask { (index, try await worker.prepare(index)) }
                }
                var pages: [Int: PDFPageText.Plan] = [:]
                for try await (index, plan) in tasks { pages[index] = plan }
                return pages
            }
        }
    }

    static func reread(_ input: Input, index: Int) async throws -> String {
        let source = try Source(input)
        guard index >= 0, index < source.count, let image = try autoreleasepool(invoking: {
            try source.read(at: index, fullPage: true).image
        }) else { throw ConversionError("Couldn’t load the original page.") }
        try Task.checkCancellation()
        let lines = try await VisionReader.read(image, style: .smallPrint, embedded: [], region: PageContent.full)
        return try Layout.markdown(lines)
    }

    static func convert(_ input: Input, checkSource: () throws -> Void, progress: Converter.Progress) async throws -> Document {
        var source = try Source(input)
        let count = source.count
        guard count <= 2_000 else {
            throw ConversionError(input.isPDF ? "Use Open PDF Pages to read up to 2,000 pages at a time."
                                               : "Choose an image with up to 2,000 pages.")
        }
        var result = PageAssembly()
        var recognised = 0
        var scanned = Set<Int>()
        var review = Set<Int>()
        var figures = Set<Int>()
        var skipped: [Int] = []
        var previewed = false
        var waitingForFirstScan = false

        func commit(_ output: Reading) async throws {
            try Task.checkCancellation()
            let previous = result.offsets.count
            if scanned.contains(output.index) { waitingForFirstScan = false }
            if output.checkFigures { figures.insert(output.index) }
            if scanned.contains(output.index), needsReview(output.text) {
                review.insert(output.index)
            }
            try result.insert(output.text, at: output.index)
            if result.offsets.count > previous, result.offsets.count < count {
                var report = PageProgress(current: result.offsets.count + 1, total: count,
                                          startingVision: waitingForFirstScan)
                if !previewed, !result.blocks.text.isEmpty {
                    // Copy one bounded excerpt. Holding the growing output
                    // in the UI would force a full copy for each new page.
                    report.firstText = String(result.blocks.text.prefix(6_000))
                    previewed = true
                }
                await progress(report)
            }
        }

        if count > 1 { await progress(PageProgress(current: 1, total: count)) }
        // Bound both parallelism and the amount of work that can pile up
        // out of order if an early scan takes longer.
        try await withThrowingTaskGroup(of: Reading.self) { tasks in
            var budget = ScanBudget()
            let parallel = input.isPDF && count >= 12 ? min(budget.requests, 4) : (input.reading == .automatic ? 0 : 1)
            var workers: [TextWorker] = []
            var firstPlan = 0
            var prepared: [Int: PDFPageText.Plan] = [:]
            for index in 0..<count {
                try Task.checkCancellation()
                while budget.full || index - result.offsets.count >= 8 {
                    guard let page = try await tasks.next() else {
                        throw ConversionError("Couldn’t finish reading the PDF or image.")
                    }
                    budget.finish(page.index)
                    try await commit(page)
                }
                try Task.checkCancellation()
                if prepared.isEmpty, parallel > 0 {
                    // PDFKit keeps decoded pages with the document. Rotate
                    // the owners, never the page indices or pending results.
                    if workers.isEmpty || index - firstPlan >= 256 {
                        try checkSource()
                        workers = try (0..<parallel).map { _ in try TextWorker(input) }
                        firstPlan = index
                    }
                    let end = min(index + parallel, count, result.offsets.count + 8)
                    prepared = try await TextWorker.prepare(index..<end, with: workers)
                }
                let plan = prepared.removeValue(forKey: index)
                if let plan, plan.region == nil || input.reading == .textOnly {
                    if plan.region != nil { skipped.append(index) }
                    try await commit(Reading(index: index, text: Layout.markdown(plan.text), checkFigures: false))
                    continue
                }
                // Rendered pages cost much more than text. Limit this
                // cache by scans actually rendered, including mixed PDFs.
                if input.isPDF, recognised > 0, recognised.isMultiple(of: 24) {
                    try checkSource()
                    source = try Source(input)
                }
                let page = try Page(from: source, at: index, plan: plan)
                guard let image = page.content.image else {
                    try await commit(page.markdown(at: index, pdf: input.isPDF))
                    continue
                }
                if recognised == 0 {
                    waitingForFirstScan = true
                    await progress(PageProgress(current: result.offsets.count + 1, total: count, startingVision: true))
                }
                recognised += 1
                scanned.insert(index)
                // Reserve both requests for a tiled page, plus space for
                // its greyscale working copy. Very large rasters run alone.
                let large = image.width * image.height > 8_000_000
                let slots = large ? budget.requests : (page.style.tiled ? 2 : 1)
                let bytes = image.bytesPerRow * image.height
                let scratch = page.style.tiled ? 16 << 20 : (input.isPDF ? bytes : 0)
                let cost = bytes + scratch
                while !budget.fits(cost, slots: slots), let output = try await tasks.next() {
                    budget.finish(output.index)
                    try await commit(output)
                }
                try Task.checkCancellation()
                tasks.addTask { try await page.markdown(at: index, pdf: input.isPDF) }
                budget.reserve(cost, slots: slots, for: index)
            }
            for try await output in tasks { try await commit(output) }
        }

        guard result.offsets.count == count else {
            throw ConversionError("Couldn’t finish reading the PDF or image.")
        }
        let empty = result.empty
        func positions(_ pages: [Int]) -> String {
            let numbers = pages.prefix(8).map { String(input.pageNumber($0)) }.joined(separator: ", ")
            return (pages.count == 1 ? "page " : "pages ") + numbers + (pages.count > 8 ? " and \(pages.count - 8) more" : "")
        }
        var notices = empty.isEmpty ? [] : ["No text found on \(positions(empty.map { $0 - 1 }))."]
        if !skipped.isEmpty {
            notices.insert("Text only · Skipped recognition on \(positions(skipped)). Check the original for text in images.", at: 0)
        }
        if !review.isEmpty {
            notices.append("Check table cells on \(positions(review.sorted())). Some values may be missing or grouped together.")
        }
        if !figures.isEmpty {
            notices.append("Check table values on \(positions(figures.sorted())). Ambiguous digits or overlapping cells may affect these tables.")
        }
        review.formUnion(skipped)
        review.formUnion(figures)
        review.formUnion(empty.map { $0 - 1 })
        return Document(source: input, markdown: result.blocks.text, pageRanges: result.ranges,
                        recognisedPages: recognised, notices: notices, reviewPages: review.sorted())
    }

    /// Ask for human review, never populate a blank or change a value.
    static func needsReview(_ text: String) -> Bool {
        var blanks = 0
        for line in text.split(separator: "\n") where line.hasPrefix("|") {
            let values = line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard values.count >= 3, values.contains(where: { $0.contains(where: \.isNumber) }) else { continue }
            if values.contains("") { blanks += 1 }
            if blanks >= 2 || values.contains(where: { $0.count >= 6 && Set($0.lowercased()).count <= 2 && $0.first?.isLetter == true }) {
                return true
            }
        }
        return false
    }

    static func whitePaper(_ width: Int, _ height: Int, compact: Bool = false,
                           draw: (CGContext) -> Void) throws -> CGImage {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue) else {
            throw ConversionError("Couldn’t prepare the page for recognition.")
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        if compact, let gray = try monochrome(context) { return gray }
        guard let image = context.makeImage() else {
            throw ConversionError("Couldn’t render the page for recognition.")
        }
        return image
    }

    /// Only pack true monochrome pixels. Even one coloured annotation
    /// keeps the original RGB page. Vision then needs fewer input buffers
    /// for the common case of grey scans in a long PDF.
    private static func monochrome(_ context: CGContext) throws -> CGImage? {
        guard let data = context.data else { return nil }
        let w = context.width, h = context.height
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var plane = Data(count: w * h)
        let neutral = try plane.withUnsafeMutableBytes { raw -> Bool in
            let output = raw.bindMemory(to: UInt8.self)
            for y in 0..<h {
                if y.isMultiple(of: 128) { try Task.checkCancellation() }
                let source = pixels.advanced(by: y * context.bytesPerRow)
                for x in 0..<w {
                    let sample = source[x * 4]
                    if sample != source[x * 4 + 1] || sample != source[x * 4 + 2] { return false }
                    output[y * w + x] = sample
                }
            }
            return true
        }
        guard neutral else { return nil }
        guard let provider = CGDataProvider(data: plane as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw ConversionError("Couldn’t prepare this greyscale page.") }
        return image
    }
}

/// Keep the source order even when recognition finishes out of order.
/// The editor uses UTF-16 offsets. File size limits apply to the UTF-8 bytes.
struct PageAssembly {
    private(set) var blocks = Blocks()
    private(set) var offsets: [Int] = []
    private(set) var ranges: [NSRange] = []
    private(set) var empty: [Int] = []
    private var position = 0
    private var waiting: [Int: String] = [:]
    private var pendingBytes = 0

    mutating func insert(_ text: String, at index: Int) throws {
        pendingBytes += text.utf8.count
        guard pendingBytes + blocks.text.utf8.count <= Limits.output else { throw Limits.tooLarge }
        waiting[index] = text
        while let next = waiting.removeValue(forKey: offsets.count) {
            pendingBytes -= next.utf8.count
            if next.isEmpty {
                empty.append(offsets.count + 1)
            } else if position > 0 {
                position += 2
            }
            offsets.append(position)
            let length = next.utf16.count
            ranges.append(NSRange(location: position, length: length))
            try blocks.add(next)
            position += length
        }
    }
}
