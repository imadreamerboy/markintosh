import CoreGraphics
import Foundation

/// A heading, watermark or page number can coexist with a pasted scan.
/// Inspect the images actually drawn on a page, including inside Form XObjects.
/// A small coverage mask counts overlapping images only once.
final class PDFArtwork {
    private let embedded: [Fragment]
    private var mask = [Bool](repeating: false, count: 32 * 32)
    private var area = 0
    private lazy var textMask = coverage()
    private var bounds = CGRect.null
    private var transforms: [CGAffineTransform]
    private var depth = 0
    private var operations = 0
    private var raster: CGSize?
    private var otherMarks = false
    private var needsOCR: Bool { area >= 120 }

    private init(embedded: [Fragment], transform: CGAffineTransform) {
        self.embedded = embedded
        transforms = [transform]
    }

    static func inspect(_ page: CGPDFPage, transform: CGAffineTransform,
                        embedded: [Fragment]) throws -> PDFArtwork {
        let artwork = PDFArtwork(embedded: embedded, transform: transform)
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        artwork.scan(stream)
        if artwork.operations > 100_000 { throw Limits.tooLarge }
        return artwork
    }

    var region: CGRect? {
        if embedded.isEmpty { return PageContent.full }
        guard needsOCR else { return nil }
        // A plot or scanned insert does not require recognising the digital
        // paragraphs around it. Keep a little white space for edge glyphs.
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let box = bounds.insetBy(dx: -0.008, dy: -0.008).intersection(unit)
        // A near-page scan benefits from the original margins. There is
        // little work to save when the crop keeps over two thirds of it.
        return box.width * box.height < 2 / 3 ? box : unit
    }

    /// Avoid re-interpolating a single paper scan above its own resolution.
    /// Keep a floor of 144 dpi. Vector and mixed pages retain 216 dpi.
    func scale(for page: CGSize) -> CGFloat {
        guard embedded.isEmpty, !otherMarks, let raster, bounds.width >= 0.99, bounds.height >= 0.99 else { return 3 }
        let horizontal = raster.width / page.width
        let vertical = raster.height / page.height
        guard abs(horizontal - vertical) < 0.01 else { return 3 }
        return min(3, max(2, max(horizontal, vertical)))
    }

    private func scan(_ content: CGPDFContentStreamRef) {
        guard let table = CGPDFOperatorTableCreate() else { operations = 100_001; return }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { scanner, info in
            let state = context(info)
            guard state.transforms.count < 512 else {
                state.operations = 100_001
                CGPDFScannerStop(scanner)
                return
            }
            if let transform = state.transforms.last { state.transforms.append(transform) }
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let state = context(info)
            if state.transforms.count > 1 { state.transforms.removeLast() }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let state = context(info)
            var v = [CGFloat](repeating: 0, count: 6)
            for i in v.indices.reversed() {
                guard CGPDFScannerPopNumber(scanner, &v[i]) else { return }
            }
            state.concat(v)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            let state = context(info)
            state.operations += 1
            if state.operations <= 100_000 { state.draw(scanner) }
            // Later images on this page must also be inside the crop.
            if (state.area == 1_024 && !state.embedded.isEmpty) || state.operations > 100_000 {
                CGPDFScannerStop(scanner)
            }
        }
        CGPDFOperatorTableSetCallback(table, "BI") { scanner, info in
            let state = context(info)
            state.operations += 1
            guard state.operations <= 100_000 else { CGPDFScannerStop(scanner); return }
            state.otherMarks = true
            state.markImage()
        }
        if embedded.isEmpty {
            for name in ["B", "b", "B*", "b*", "f", "F", "f*", "S", "s", "sh", "Tj", "TJ", "'", "\""] {
                CGPDFOperatorTableSetCallback(table, name) { _, info in context(info).otherMarks = true }
            }
        }
        let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        CGPDFScannerScan(scanner)
    }

    private func concat(_ v: [CGFloat]) {
        let transform = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
        let i = transforms.count - 1
        transforms[i] = transform.concatenating(transforms[i])
    }

    private func draw(_ scanner: CGPDFScannerRef) {
        var key: UnsafePointer<CChar>?
        var object: CGPDFStreamRef?
        var subtype: UnsafePointer<CChar>?
        let content = CGPDFScannerGetContentStream(scanner)
        guard CGPDFScannerPopName(scanner, &key), let key,
              let value = CGPDFContentStreamGetResource(content, "XObject", key),
              CGPDFObjectGetValue(value, .stream, &object), let object,
              let dictionary = CGPDFStreamGetDictionary(object),
              CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { return }
        switch String(cString: subtype) {
        case "Image":
            var width = 0, height = 0
            if embedded.isEmpty, area == 0,
               CGPDFDictionaryGetInteger(dictionary, "Width", &width),
               CGPDFDictionaryGetInteger(dictionary, "Height", &height),
               width > 0, height > 0 {
                raster = CGSize(width: width, height: height)
            } else {
                raster = nil
            }
            markImage()
        case "Form":
            guard depth < 12 else { operations = 100_001; return }
            let previous = transforms
            depth += 1
            defer { depth -= 1; transforms = previous }
            transforms = [previous[previous.count - 1]]
            var matrix: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dictionary, "Matrix", &matrix), let matrix {
                var v = [CGFloat](repeating: 0, count: 6)
                for i in v.indices where !CGPDFArrayGetNumber(matrix, i, &v[i]) { return }
                concat(v)
            }
            var resources: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
            let form = CGPDFContentStreamCreateWithStream(object, resources ?? dictionary, content)
            defer { CGPDFContentStreamRelease(form) }
            scan(form)
        default: break
        }
    }

    private func markImage() {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let image = unit.applying(transforms[transforms.count - 1]).intersection(unit)
        guard !image.isEmpty, image.width.isFinite, image.height.isFinite else { return }
        if hasTextLayer(over: image) { return }
        bounds = bounds.union(image)
        for y in Int(image.minY * 32)..<min(32, Int(ceil(image.maxY * 32))) {
            for x in Int(image.minX * 32)..<min(32, Int(ceil(image.maxX * 32))) {
                let i = y * 32 + x
                if !mask[i] {
                    area += 1
                    mask[i] = true
                }
            }
        }
    }

    // Sample coverage once per page. A watermark or a few labels are not
    // a searchable layer, even if they all land inside the scan.
    private func coverage() -> [UInt64] {
        var rows = [UInt64](repeating: 0, count: 64)
        for line in embedded {
            let box = PageContent.full.intersection(line.box)
            guard !box.isEmpty else { continue }
            let left = Int(box.minX * 64), right = min(64, Int(ceil(box.maxX * 64)))
            let bits = (UInt64.max << left) & (UInt64.max >> (64 - right))
            for y in Int(box.minY * 64)..<min(64, Int(ceil(box.maxY * 64))) {
                rows[y] |= bits
            }
        }
        return rows
    }

    private func hasTextLayer(over image: CGRect) -> Bool {
        guard embedded.count >= 5 else { return false }
        let left = Int(image.minX * 64), right = min(64, Int(ceil(image.maxX * 64)))
        let bottom = Int(image.minY * 64), top = min(64, Int(ceil(image.maxY * 64)))
        let width = right - left, height = top - bottom
        guard width >= 5, height >= 5 else { return false }
        let bits = (UInt64.max << left) & (UInt64.max >> (64 - right))
        var covered = 0, bands = 0
        for y in bottom..<top {
            let count = (textMask[y] & bits).nonzeroBitCount
            covered += count
            if count * 5 >= width { bands |= 1 << (4 * (y - bottom) / height) }
        }
        return bands.nonzeroBitCount >= 3 && covered * 4 >= width * height
    }
}

private func context(_ pointer: UnsafeMutableRawPointer?) -> PDFArtwork {
    // All callbacks above execute synchronously within this object's scan().
    Unmanaged<PDFArtwork>.fromOpaque(pointer!).takeUnretainedValue()
}
