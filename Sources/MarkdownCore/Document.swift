import Foundation

package struct ConversionError: LocalizedError {
    let message: String
    package init(_ message: String) { self.message = message }
    package var errorDescription: String? { message }
}

package enum PDFReading: Sendable {
    case automatic, textOnly, vision
}

package enum Input: Sendable {
    case file(URL)
    case screenshot(Data)
    case section(URL, ClosedRange<Int>, reading: PDFReading)

    static let images = ["png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "bmp", "gif", "webp"]
    static let packages = [
        "docx", "docm", "xlsx", "xlsm", "pptx", "pptm", "ppsx", "ppsm", "odt", "ods", "odp", "epub",
    ]
    package static let extensions = images + packages + [
        "pdf", "txt", "text", "md", "markdown", "csv", "tsv", "rtf", "html", "htm",
        "json", "jsonl", "xml", "ipynb",
    ]
    package var file: URL? {
        switch self {
        case .file(let url), .section(let url, _, _): url
        case .screenshot: nil
        }
    }
    package var pages: ClosedRange<Int>? {
        if case .section(_, let range, _) = self { return range }
        return nil
    }
    package var reading: PDFReading {
        if case .section(_, _, let reading) = self { return reading }
        return .automatic
    }
    package func pageNumber(_ index: Int) -> Int { (pages?.lowerBound ?? 1) + index }
    private var suffix: String {
        guard let pages else { return "" }
        let label = pages.lowerBound == pages.upperBound
            ? "p. \(pages.lowerBound)" : "pp. \(pages.lowerBound)–\(pages.upperBound)"
        switch reading {
        case .automatic: return label
        case .textOnly: return label + " · text only"
        case .vision: return label + " · OCR"
        }
    }
    package var name: String {
        guard let file else { return "Pasted image" }
        return file.lastPathComponent + (pages == nil ? "" : " · \(suffix)")
    }
    var format: String { file?.pathExtension.lowercased() ?? "png" }
    package var isPDF: Bool { format == "pdf" }
    package var canPreview: Bool { isPDF || Input.images.contains(format) }
    package var suggestedName: String {
        guard let file else { return "Pasted image.md" }
        if pages != nil { return file.deletingPathExtension().lastPathComponent + " " + suffix + ".md" }
        return file.deletingPathExtension().lastPathComponent + (format == "md" ? " converted.md" : ".md")
    }

    /// Keep a PDF selection in printed page positions (one-based). All
    /// offsets in PageMap and the queue remain relative to this selection.
    package static func pdfPages(_ notation: String, in file: URL, total: Int? = nil,
                                 reading: PDFReading = .automatic) throws -> Input {
        guard local(file), file.pathExtension.lowercased() == "pdf" else {
            throw ConversionError("Choose a local PDF to read individual pages.")
        }
        let fields = notation.components(separatedBy: CharacterSet(charactersIn: "-–—"))
            .map { $0.trimmed }
        guard (1...2).contains(fields.count),
              fields.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let first = Int(fields[0]), let last = Int(fields[fields.count - 1]),
              first > 0, last >= first else {
            throw ConversionError("Enter one page or a range, such as 8 or 12–20.")
        }
        if let total, last > total { throw ConversionError("Choose a page from 1 to \(total).") }
        guard last - first < 2_000 else { throw ConversionError("Choose up to 2,000 pages at a time.") }
        return .section(file, first...last, reading: reading)
    }

    static func local(_ url: URL) -> Bool {
        url.isFileURL && ((url.host ?? "").isEmpty || url.host == "localhost")
    }

    package static func select(_ urls: [URL]) throws -> Input {
        guard urls.count == 1, let url = urls.first, local(url) else {
            throw ConversionError("Choose one file from your Mac.")
        }
        guard extensions.contains(url.pathExtension.lowercased()) else {
            throw ConversionError("This file type isn’t supported. Try a PDF, image, modern Office document or text file.")
        }
        guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw ConversionError("Choose a file instead of a folder.")
        }
        return .file(url)
    }
}

private struct FileSnapshot: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let modified: time_t
    let nanoseconds: Int
    let bytes: off_t

    init(_ url: URL) throws {
        var metadata = stat()
        guard stat(url.path, &metadata) == 0 else {
            throw ConversionError("Couldn’t open \(url.lastPathComponent). Check the file in Finder.")
        }
        device = metadata.st_dev
        inode = metadata.st_ino
        modified = metadata.st_mtimespec.tv_sec
        nanoseconds = metadata.st_mtimespec.tv_nsec
        bytes = metadata.st_size
    }

    func isSameFile(as other: FileSnapshot?) -> Bool {
        device == other?.device && inode == other?.inode
    }

    func check(_ input: Input) throws {
        if let file = input.file, try FileSnapshot(file) != self {
            throw ConversionError("The original file has changed. Choose File → Reload Source to compare again.")
        }
    }
}

package struct Document: Sendable {
    package let id = UUID()
    package let source: Input
    package let markdown: String
    package let pageRanges: [NSRange]
    package let recognisedPages: Int
    package let notices: [String]
    package let reviewPages: [Int]
    fileprivate var original: FileSnapshot?

    package init(source: Input, markdown: String, pageRanges: [NSRange] = [],
                 recognisedPages: Int = 0, notices: [String] = [], reviewPages: [Int] = []) {
        self.source = source
        self.markdown = markdown
        self.pageRanges = pageRanges
        self.recognisedPages = recognisedPages
        self.notices = notices
        self.reviewPages = reviewPages
    }

    package func checkSource() throws {
        try original?.check(source)
    }

    package func save(to destination: URL, edits: String? = nil) throws {
        try Document.write(edits ?? markdown, to: destination, sources: [source], documents: [self])
    }

    package static func write(_ text: String, to destination: URL, sources: [Input], documents: [Document],
                              using writer: (Data, URL, Data.WritingOptions) throws -> Void = {
                                  try $0.write(to: $1, options: $2)
                              }) throws {
        try checkDestination(destination, sources: sources, documents: documents)
        try writer(Data(text.utf8), destination, .atomic)
    }

    /// Resolve both names *after* a replacement. On a case-insensitive
    /// volume, a different spelling of the name reaches the new inode too.
    package static func sameFile(_ first: URL, _ second: URL) -> Bool {
        guard let a = try? FileSnapshot(first), let b = try? FileSnapshot(second) else { return false }
        return a.isSameFile(as: b)
    }

    package static func checkDestination(_ url: URL, sources: [Input], documents: [Document]) throws {
        guard Input.local(url) else { throw ConversionError("Choose a local destination.") }
        let target = try? FileSnapshot(url)
        let destination = url.standardizedFileURL.resolvingSymlinksInPath()
        let original = documents.contains { $0.original?.isSameFile(as: target) == true }
        let inUse = sources.compactMap(\.file).contains { source in
            source.standardizedFileURL.resolvingSymlinksInPath() == destination
                || target?.isSameFile(as: try? FileSnapshot(source)) == true
        }
        if original || inUse {
            throw ConversionError("Choose a different name to keep the original file.")
        }
    }
}

package struct PageProgress: Sendable {
    package let current: Int
    package let total: Int
    package var firstText: String? = nil
    package var startingVision = false
}

package enum Converter {
    package typealias Progress = @Sendable (PageProgress) async -> Void

    private static func check(_ input: Input) throws -> FileSnapshot? {
        guard let url = input.file else { return nil }
        _ = try Input.select([url])
        let snapshot = try FileSnapshot(url)
        let limit = input.canPreview || Input.packages.contains(input.format) ? 512 : 16
        guard snapshot.bytes <= off_t(limit * 1_048_576) else {
            throw ConversionError("This file exceeds the \(limit) MiB limit. Try a smaller document.")
        }
        return snapshot
    }

    @concurrent package static func pageCount(_ url: URL) async throws -> Int {
        let input = Input.file(url)
        _ = try check(input)
        return try PageReader.pdfCount(input)
    }

    /// An explicit second reading. The caller decides whether to use it.
    @concurrent package static func readPage(_ document: Document, index: Int) async throws -> String {
        guard document.source.canPreview, document.pageRanges.indices.contains(index) else {
            throw ConversionError("Choose a page from the original document.")
        }
        try Task.checkCancellation()
        try document.checkSource()
        let text = try await PageReader.reread(document.source, index: index)
        try Task.checkCancellation()
        try document.checkSource()
        guard !text.trimmed.isEmpty else { throw ConversionError("Vision found no text on this page.") }
        return text
    }

    @concurrent package static func convert(_ input: Input, progress: Progress = { _ in }) async throws -> Document {
        try Task.checkCancellation()
        let original = try check(input)
        var result: Document
        if input.canPreview {
            result = try await PageReader.convert(input, checkSource: { try original?.check(input) }, progress: progress)
        } else if let url = input.file {
            if Input.packages.contains(input.format) {
                result = try PackageReader.read(url, input: input)
            } else {
                result = try TextReader.read(url, input: input)
            }
        } else {
            throw ConversionError("Choose a supported file or paste an image.")
        }
        try Task.checkCancellation()
        result.original = original
        try result.checkSource()
        guard result.markdown.contains(where: { !$0.isWhitespace }) else {
            if input.reading == .textOnly {
                throw ConversionError("No selectable text was found. Open the PDF with text recognition enabled to read scans.")
            }
            throw ConversionError("No readable text was found in \(input.name).")
        }
        guard result.markdown.utf8.count <= Limits.output else { throw Limits.tooLarge }
        return result
    }
}

enum Limits {
    static let output = 16 * 1_048_576
    static let tooLarge = ConversionError("This document is too large or complex. Try a smaller section.")
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var singleLine: String { split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
