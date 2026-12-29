import MarkdownCore
import AppKit
import PDFKit
import Testing
@testable import Markintosh

private func paper(width: Int, height: Int) throws -> CGImage {
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    context.setFillColor(CGColor(gray: 0.3, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

@Test @MainActor func pdfAndTiffShowEveryPageInOrder() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let pdfURL = root.appendingPathComponent("two pages.pdf")
    let tiffURL = root.appendingPathComponent("two pages.tiff")
    let pdf = PDFDocument()
    let tiff = try #require(CGImageDestinationCreateWithURL(tiffURL as CFURL, "public.tiff" as CFString, 2, nil))
    for image in try [paper(width: 240, height: 100), paper(width: 100, height: 240)] {
        let page = try #require(PDFPage(image: NSImage(cgImage: image, size: .zero)))
        pdf.insert(page, at: pdf.pageCount)
        CGImageDestinationAddImage(tiff, image, nil)
    }
    #expect(pdf.write(to: pdfURL))
    #expect(CGImageDestinationFinalize(tiff))
    for url in [pdfURL, tiffURL] {
        let input = try Input.select([url])
        let first = try await PageImage.read(input, index: 0)
        let second = try await PageImage.read(input, index: 1)
        #expect(first.count == 2 && second.count == 2)
        #expect(first.image.width > first.image.height)
        #expect(second.image.width < second.image.height)
        await #expect(throws: ConversionError.self) { try await PageImage.read(input, index: 2) }
    }
}
