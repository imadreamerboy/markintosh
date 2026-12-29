import Foundation

/// Resolve an Open panel, Finder drop or paste without reading file contents.
/// Direct selections stay in order. Folder contents follow Finder's natural order.
package struct FileSelection: Sendable {
    package private(set) var inputs: [Input] = []
    package private(set) var skipped = 0
    package private(set) var issues: [String] = []
    package private(set) var firstDuplicate: URL?
    private var seen = Set<URL>()
    private static let ignored: Set<String> = ["node_modules", "__pycache__", "venv", "Pods", "DerivedData"]
    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey,
    ]

    @concurrent package static func resolve(_ urls: [URL], limit: Int = 1_000,
                                            excluding existing: Set<URL> = []) async throws -> FileSelection {
        try enumerate(urls, limit: limit, existing: existing)
    }

    private static func enumerate(_ urls: [URL], limit: Int, existing: Set<URL>) throws -> FileSelection {
        var selection = FileSelection(seen: existing)
        let manager = FileManager.default
        for url in urls {
            try Task.checkCancellation()
            guard Input.local(url) else {
                selection.issues.append("Choose files on your Mac. Web links aren’t supported.")
                continue
            }
            do {
                let info = try url.resourceValues(forKeys: Set(keys))
                if info.isSymbolicLink == true {
                    selection.issues.append("Choose the original file for \(url.lastPathComponent).")
                } else if info.isDirectory == true && info.isPackage != true {
                    var errors: [String] = []
                    guard let files = manager.enumerator(
                        at: url, includingPropertiesForKeys: keys,
                        options: [.skipsHiddenFiles, .skipsPackageDescendants],
                        errorHandler: { file, error in
                            if errors.count < 8 { errors.append("\(file.lastPathComponent) · \(error.localizedDescription)") }
                            return true
                        }
                    ) else {
                        selection.issues.append("Couldn’t open \(url.lastPathComponent).")
                        continue
                    }
                    var children: [URL] = []
                    for case let file as URL in files {
                        try Task.checkCancellation()
                        let values: URLResourceValues
                        do {
                            values = try file.resourceValues(forKeys: Set(keys))
                        } catch {
                            if errors.count < 8 { errors.append("\(file.lastPathComponent) · \(error.localizedDescription)") }
                            continue
                        }
                        if values.isDirectory == true {
                            if values.isSymbolicLink == true || values.isPackage == true ||
                                ignored.contains(file.lastPathComponent) { files.skipDescendants() }
                            continue
                        }
                        guard values.isRegularFile == true, values.isSymbolicLink != true,
                              Input.extensions.contains(file.pathExtension.lowercased()) else {
                            selection.skipped += 1
                            continue
                        }
                        if selection.claim(file) { children.append(file) }
                        guard selection.inputs.count + children.count <= limit else { throw tooMany }
                    }
                    selection.issues += errors
                    for child in children.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) {
                        selection.inputs.append(.file(child))
                    }
                } else if info.isRegularFile == true && Input.extensions.contains(url.pathExtension.lowercased()) {
                    if selection.claim(url) { selection.inputs.append(.file(url)) }
                } else {
                    selection.issues.append("Can’t convert \(url.lastPathComponent). Choose a supported document.")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as ConversionError {
                throw error
            } catch {
                selection.issues.append("\(url.lastPathComponent) · \(error.localizedDescription)")
            }
            guard selection.inputs.count <= limit else { throw tooMany }
        }
        if selection.inputs.isEmpty && selection.firstDuplicate == nil {
            throw ConversionError(selection.issues.first ?? "No supported documents were found in this folder.")
        }
        return selection
    }

    private static let tooMany = ConversionError("Choose fewer files or a smaller folder. A batch can contain up to 1,000 files.")

    private mutating func claim(_ url: URL) -> Bool {
        let path = url.standardizedFileURL
        if seen.insert(path).inserted { return true }
        if firstDuplicate == nil { firstDuplicate = path }
        skipped += 1
        return false
    }
}

/// A snapshot of exactly what was selected when a save panel opened.
package struct Export: Sendable {
    package let document: Document
    package let text: String
    package init(_ document: Document, text: String) {
        self.document = document
        self.text = text
    }

    package static func combined(_ items: [Export]) throws -> String {
        guard let first = items.first else { throw ConversionError("Select at least one finished document.") }
        if items.count == 1 { return first.text }
        var result = ""
        for (index, item) in items.enumerated() {
            let name = item.document.source.name.singleLine
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "<", with: "&lt;")
            let heading = (result.isEmpty ? "" : "\n\n") + "# " + name + "\n\n"
            let end = index + 1 == items.count ? "" : Markdown.terminatingFence(item.text)
            guard result.utf8.count + heading.utf8.count + item.text.utf8.count + end.utf8.count <= 64 * 1_048_576 else {
                throw ConversionError("The combined file would exceed 64 MiB. Save separate files instead.")
            }
            result += heading
            result += item.text
            result += end
        }
        return result
    }

    package struct Outcome: Sendable {
        package let id: UUID
        package let saved: URL?
        package let error: String?
    }

    package enum Destination: Sendable {
        case folder(URL)
        case besideOriginals
    }

    /// Save a batch without replacing existing files. Rename on the same
    /// volume, with exclusive creation, to avoid a check-then-write race.
    @concurrent package static func separate(_ items: [Export], to destination: Destination) async throws -> [Outcome] {
        switch destination {
        case .folder(let folder):
            guard Input.local(folder), try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw ConversionError("Choose a folder for the Markdown files.")
            }
        case .besideOriginals:
            guard items.allSatisfy({ $0.document.source.file.map(Input.local) == true }) else {
                throw ConversionError("Pasted images have no original folder. Choose Save Files instead.")
            }
        }
        var reports: [Outcome] = []
        for item in items {
            do {
                let folder: URL
                switch destination {
                case .folder(let url): folder = url
                case .besideOriginals:
                    try item.document.checkSource()
                    guard let file = item.document.source.file else { throw ConversionError("Missing original file.") }
                    folder = file.deletingLastPathComponent()
                }
                let url = try item.writeNewFile(in: folder)
                reports.append(Outcome(id: item.document.id, saved: url, error: nil))
            } catch {
                reports.append(Outcome(id: item.document.id, saved: nil,
                                       error: "\(item.document.source.name) · \(error.localizedDescription)"))
            }
        }
        return reports
    }

    private func writeNewFile(in folder: URL) throws -> URL {
        let temp = folder.appendingPathComponent(".markintosh-\(UUID().uuidString).tmp")
        try Data(text.utf8).write(to: temp, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temp) }
        var name = String(document.source.suggestedName.dropLast(3))
        while name.utf8.count > 220 { name.removeLast() }
        if name.isEmpty || name.hasPrefix(".") { name = "Document " + name }
        for index in 0..<10_000 {
            let target = folder.appendingPathComponent(name + (index == 0 ? "" : "_\(index)") + ".md")
            let status = temp.withUnsafeFileSystemRepresentation { source in
                target.withUnsafeFileSystemRepresentation { destination in
                    renamex_np(source!, destination!, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                }
            }
            if status == 0 { return target }
            if status != EEXIST {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(status), userInfo: [NSFilePathErrorKey: target.path])
            }
        }
        throw ConversionError("There are too many files with the same name in this folder.")
    }
}
