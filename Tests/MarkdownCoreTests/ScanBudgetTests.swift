import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import MarkdownCore

@Test func concurrencyIsBoundedByBothMemoryAndProcessorCount() {
    var small = ScanBudget(processors: 8, memory: 8 << 30, lowPower: false)
    #expect(small.requests == 2)
    small.reserve(24 << 20, for: 0)
    #expect(!small.fits(10 << 20))
    #expect(small.fits(8 << 20))
    small.reserve(7 << 20, for: 1)
    #expect(small.full && !small.fits(1))
    small.finish(1)
    #expect(small.used == 24 << 20)
    small.finish(0)
    #expect(small.fits(36 << 20))
    #expect(ScanBudget(processors: 10, memory: 32 << 30, lowPower: false).requests == 6)
    #expect(ScanBudget(processors: 10, memory: 32 << 30, lowPower: true).requests == 2)
    #expect(ScanBudget(processors: 4, memory: 64 << 30, lowPower: false).requests == 2)
}

@Test func greyscalePackingRequiresAllPixelsToBeNeutral() throws {
    let grey = try PageReader.whitePaper(349, 240, compact: true) { c in
        c.setFillColor(gray: 0, alpha: 1)
        c.fill(CGRect(x: 10, y: 7, width: 7, height: 6))
    }
    #expect(grey.bitsPerPixel == 8)
    let bytes = try #require(grey.dataProvider?.data)
    let buffer = try #require(CFDataGetBytePtr(bytes))
    #expect(buffer[(240 - 8) * 349 + 10] == 0)
    #expect(buffer[7 * 349 + 10] == 255)
    let colour = try PageReader.whitePaper(353, 241, compact: true) { c in
        c.setFillColor(red: 0.8, green: 0.1, blue: 0.2, alpha: 1)
        c.fill(CGRect(x: 352, y: 0, width: 1, height: 1))
    }
    #expect(colour.bitsPerPixel == 32)
}

@Test func twoTilesReserveTwoRequestsAndAHugePageRunsAlone() {
    var budget = ScanBudget(processors: 8, memory: 16 << 30, lowPower: false)
    budget.reserve(22 << 20, slots: 2, for: 0)
    #expect(budget.fits(22 << 20, slots: 2))
    budget.reserve(4 << 20, for: 1)
    #expect(!budget.full && !budget.fits(22 << 20, slots: 2))
    #expect(!budget.fits(1, slots: 4))
    budget.finish(0)
    budget.finish(1)
    #expect(budget.used == 0 && budget.fits(60 << 20, slots: 4))
    budget.reserve(60 << 20, slots: 4, for: 2)
    #expect(budget.full && !budget.fits(1))
}

@Test func pdfVisionBitmapPreservesOrientationAndChannelsWithPaddedRows() throws {
    let colour = CGColorSpaceCreateDeviceRGB()
    let ci = CIContext(options: [.useSoftwareRenderer: true])
    for grey in [false, true] {
        let page = try PageReader.whitePaper(111, 143, compact: true) { c in
            c.setFillColor(red: grey ? 0 : 1, green: 0, blue: 0, alpha: 1)
            c.fill(CGRect(x: 4, y: 120, width: 10, height: 10))
        }
        let bitmap = try VisionReader.pdfImage(page)
        #expect(bitmap.extent == CGRect(x: 0, y: 0, width: 111, height: 143))
        func pixel(at y: Int) -> [UInt8] {
            var sample = [UInt8](repeating: 0, count: 4)
            ci.render(bitmap, toBitmap: &sample, rowBytes: 4,
                      bounds: CGRect(x: 10, y: y, width: 1, height: 1),
                      format: .RGBA8, colorSpace: colour)
            return sample
        }
        #expect(pixel(at: 124) == (grey ? [0, 0, 0, 255] : [255, 0, 0, 255]))
        #expect(pixel(at: 18) == [255, 255, 255, 255])
    }
    let alpha = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: colour, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let transparent = try #require(alpha.makeImage())
    #expect(throws: ConversionError.self) { try VisionReader.pdfImage(transparent) }
}
