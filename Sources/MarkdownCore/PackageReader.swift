import Foundation
import ZIPFoundation

/// Read only named document parts, never extract the archive to the filesystem.
final class Parts {
    private let archive: Archive
    private var entries: [String: Entry] = [:]
    private var remaining = 64 * 1_048_576
    private(set) var notices: [String] = []

    init(_ url: URL) throws {
        do { archive = try Archive(url: url, accessMode: .read) }
        catch { throw ConversionError("Couldn’t open this document. It may be damaged or encrypted.") }
        for (index, entry) in archive.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            guard index < 20_000, entry.path.utf8.count <= 1024 else { throw Limits.tooLarge }
            guard entry.type == .file else { continue }
            guard entries[entry.path] == nil else {
                throw ConversionError("The document has duplicate parts.")
            }
            entries[entry.path] = entry
        }
    }

    func note(_ text: String) {
        if !notices.contains(text) { notices.append(text) }
    }

    func contains(_ path: String) -> Bool { entries[path] != nil }

    func data(_ path: String) throws -> Data {
        try Task.checkCancellation()
        guard let entry = entries[path] else {
            throw ConversionError("The document is missing \(path).")
        }
        guard entry.uncompressedSize <= min(UInt64(remaining), UInt64(Limits.output)) else { throw Limits.tooLarge }
        var result = Data()
        let checksum = try archive.extract(entry) { chunk in
            try Task.checkCancellation()
            guard chunk.count <= remaining, result.count + chunk.count <= Limits.output else { throw Limits.tooLarge }
            remaining -= chunk.count
            result.append(chunk)
        }
        guard checksum == entry.checksum, result.count == entry.uncompressedSize else {
            throw ConversionError("The document part \(path) is damaged.")
        }
        return result
    }

    func xml(_ path: String) throws -> XMLElement { try Markup.parse(data(path)) }

    /// Resolve package paths only. A relationship never becomes a file URL or a network request.
    static func resolve(_ path: String, from file: String) throws -> String {
        guard let raw = path.split(separator: "#", maxSplits: 1).first,
              let value = String(raw).removingPercentEncoding, !value.contains(":"),
              !value.contains("\\"), !value.hasPrefix("//") else {
            throw ConversionError("Invalid reference in the document.")
        }
        var parts = value.hasPrefix("/") ? [] : Array(file.split(separator: "/").dropLast())
        for part in value.split(separator: "/") where part != "." {
            if part == ".." {
                guard !parts.isEmpty else { throw ConversionError("Invalid document path.") }
                parts.removeLast()
            } else {
                parts.append(part)
            }
        }
        return parts.joined(separator: "/")
    }

    struct Relationship {
        let target: String
        let type: String
        let external: Bool
    }

    func links(for file: String) throws -> [String: Relationship] {
        var components = file.components(separatedBy: "/")
        let name = components.removeLast()
        let path = (components + ["_rels", name + ".rels"]).joined(separator: "/")
        guard contains(path) else { return [:] }
        var result: [String: Relationship] = [:]
        for item in try xml(path).children("Relationship") {
            guard let key = item.attr("Id"), let target = item.attr("Target"), let type = item.attr("Type") else {
                throw ConversionError("An Office relationship is incomplete.")
            }
            let external = item.attr("TargetMode") == "External"
            let location = external ? target : try Parts.resolve(target, from: file)
            result[key] = Relationship(target: location, type: type, external: external)
        }
        return result
    }
}

enum PackageReader {
    static func read(_ url: URL, input: Input) throws -> Document {
        let parts = try Parts(url)
        let text: String
        switch input.format {
        case "docx", "docm": text = try OfficeText.word(parts)
        case "pptx", "pptm", "ppsx", "ppsm": text = try OfficeText.slides(parts)
        case "xlsx", "xlsm": text = try Spreadsheet.read(parts)
        case "epub": text = try ebook(parts)
        case "odt", "odp", "ods": text = try OpenDocument.read(parts)
        default: throw ConversionError("Unsupported document type.")
        }
        return Document(source: input, markdown: text, notices: parts.notices)
    }

    private static func ebook(_ parts: Parts) throws -> String {
        let invalid = ConversionError("The book’s reading order is missing or damaged.")
        let container = try parts.xml("META-INF/container.xml")
        guard let package = container.descendants("rootfile").first?.attr("full-path") else { throw invalid }
        let book = try parts.xml(package)
        var files: [String: String] = [:]
        for item in book.child("manifest")?.children("item") ?? [] {
            if let key = item.attr("id"), let path = item.attr("href") { files[key] = path }
        }
        var body = Blocks()
        for reference in book.child("spine")?.children("itemref") ?? [] {
            guard let key = reference.attr("idref"), let file = files[key] else { throw invalid }
            let target = try Parts.resolve(file, from: package)
            try body.add(WebPage.markdown(parts.data(target)))
        }
        return body.text
    }
}
