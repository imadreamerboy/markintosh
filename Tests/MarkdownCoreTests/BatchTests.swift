import Foundation
import Testing
@testable import MarkdownCore

private func withFolder(_ test: (URL) async throws -> Void) async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    try await test(dir)
}

@Test func folderDiscoveryIsOrderedBoundedAndDoesNotFollowLinks() async throws {
    try await withFolder { folder in
        let manager = FileManager.default
        for child in ["Notes", "node_modules", ".drafts", "__pycache__"] {
            let path = folder.appendingPathComponent(child)
            try manager.createDirectory(at: path, withIntermediateDirectories: false)
            try Data().write(to: path.appendingPathComponent("\(child).md"))
        }
        let first = folder.appendingPathComponent("page 2.txt")
        for file in ["page 10.txt", "page 2.txt", "page 1.csv", ".secret.txt", "ignore.binary"] {
            try Data().write(to: folder.appendingPathComponent(file))
        }
        try manager.createSymbolicLink(at: folder.appendingPathComponent("linked.txt"), withDestinationURL: first)
        try manager.createSymbolicLink(at: folder.appendingPathComponent("cycle"), withDestinationURL: folder)
        let found = try await FileSelection.resolve([first, folder, first])
        #expect(found.inputs.map(\.name) == ["page 2.txt", "Notes.md", "page 1.csv", "page 10.txt"])
        #expect(found.skipped >= 3)
        await #expect(throws: ConversionError.self) { try await FileSelection.resolve([folder], limit: 2) }
        await #expect(throws: ConversionError.self) {
            try await FileSelection.resolve([URL(string: "file://elsewhere/tmp/test.pdf")!])
        }
    }
}

@Test func exportingABatchKeepsExistingFilesDuplicatesAndEdits() async throws {
    try await withFolder { folder in
        let destination = folder.appendingPathComponent("Report.md")
        try Data("previous".utf8).write(to: destination)
        let a = Document(source: .file(folder.appendingPathComponent("a/Report.pdf")), markdown: "before")
        let b = Document(source: .file(folder.appendingPathComponent("b/Report.docx")), markdown: "other")
        let outputs = [Export(a, text: "new  \n"), Export(b, text: b.markdown)]
        #expect(try Export.combined([outputs[0]]) == "new  \n")
        #expect(try Export.combined(outputs) == "# Report.pdf\n\nnew  \n\n\n# Report.docx\n\nother")
        let reports = try await Export.separate(outputs, to: .folder(folder))
        try #require(reports.count == outputs.count)
        #expect(reports.map { $0.saved?.lastPathComponent } == ["Report_1.md", "Report_2.md"])
        #expect(try String(contentsOf: destination, encoding: .utf8) == "previous")
        #expect(try String(contentsOf: #require(reports[0].saved), encoding: .utf8) == "new  \n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
    }
}

@Test func twoExportsRacingForOneNameKeepBothFiles() async throws {
    try await withFolder { folder in
        let input = Input.file(folder.appendingPathComponent("Quarterly.pdf"))
        let a = Document(source: input, markdown: "A")
        let b = Document(source: input, markdown: "B")
        async let left = Export.separate([Export(a, text: a.markdown)], to: .folder(folder))
        async let right = Export.separate([Export(b, text: b.markdown)], to: .folder(folder))
        let results = try await (left, right)
        let urls = (results.0 + results.1).compactMap(\.saved)
        #expect(Set(urls).count == 2)
        let contents = try urls.map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(Set(contents) == ["A", "B"])
    }
}

@Test func aCombinedSaveCannotReplaceAnyOpenSource() async throws {
    try await withFolder { folder in
        let hidden = folder.appendingPathComponent("Unselected.md")
        try Data("source".utf8).write(to: hidden)
        let alias = folder.appendingPathComponent("Alias.md")
        try FileManager.default.linkItem(at: hidden, to: alias)
        let document = try await Converter.convert(.file(hidden))
        #expect(throws: ConversionError.self) {
            try Document.checkDestination(alias, sources: [.file(hidden)], documents: [])
        }
        #expect(throws: ConversionError.self) {
            try Document.checkDestination(alias, sources: [], documents: [document])
        }
    }
}

@Test func batchCapacityCountsNewUniqueFilesOnly() async throws {
    try await withFolder { folder in
        let first = folder.appendingPathComponent("One.txt")
        let second = folder.appendingPathComponent("Two.txt")
        for file in [first, second] { try Data("test".utf8).write(to: file) }
        let existing: Set<URL> = [first.standardizedFileURL]
        let found = try await FileSelection.resolve([folder, first, second], limit: 1, excluding: existing)
        #expect(found.inputs.map { $0.file?.standardizedFileURL } == [second.standardizedFileURL])
        let repeated = try await FileSelection.resolve([first], limit: 0, excluding: existing)
        #expect(repeated.inputs.isEmpty)
        #expect(repeated.firstDuplicate == first.standardizedFileURL)
        await #expect(throws: ConversionError.self) {
            try await FileSelection.resolve([folder], limit: 0, excluding: existing)
        }
    }
}

@Test func combinedMarkdownClosesOnlyAnUnfinishedFence() throws {
    func file(_ name: String, _ text: String) -> Export {
        Export(Document(source: .file(URL(fileURLWithPath: "/" + name)), markdown: text), text: text)
    }
    let next = file("Second.md", "Still prose.")
    let tick = String(repeating: "\u{60}", count: 4)
    for start in [tick, "~~~"] {
        let first = file("Script.md", "  \(start)swift\nprint(42)\n\(start.dropLast())")
        let combined = try Export.combined([first, next])
        #expect(combined.contains("\n" + start + "\n\n# Second.md\n\nStill prose."))
        #expect(try Export.combined([first]) == first.text)
        let closed = file("Closed.md", start + "\nbody\n" + start + start + "\n")
        #expect(try Export.combined([closed, next]).hasPrefix("# Closed.md\n\n" + closed.text + "\n\n# Second.md"))
    }
}

@Test func saveBesideHandlesNestedNamesWithoutReplacingAnOriginal() async throws {
    try await withFolder { folder in
        let child = folder.appendingPathComponent("Coast")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let first = folder.appendingPathComponent("Log.md")
        let second = child.appendingPathComponent("Log.txt")
        let previous = child.appendingPathComponent("Log.md")
        for url in [first, second, previous] { try Data("keep".utf8).write(to: url) }
        let a = try await Converter.convert(.file(first))
        let b = try await Converter.convert(.file(second))
        let items = [Export(a, text: "edited"), Export(b, text: "another")]
        let outcomes = try await Export.separate(items, to: .besideOriginals)
        let files = outcomes.compactMap(\.saved)
        #expect(files == [folder.appendingPathComponent("Log converted.md"), child.appendingPathComponent("Log_1.md")])
        #expect(try String(contentsOf: first, encoding: .utf8) == "keep")
        #expect(try String(contentsOf: previous, encoding: .utf8) == "keep")
        #expect(try String(contentsOf: #require(files.last), encoding: .utf8) == "another")
        let pasted = Document(source: .screenshot(Data()), markdown: "Image")
        await #expect(throws: ConversionError.self) {
            try await Export.separate(items + [Export(pasted, text: "draft")], to: .besideOriginals)
        }
        try FileManager.default.removeItem(at: second)
        let partial = try await Export.separate(items, to: .besideOriginals)
        try #require(partial.count == items.count)
        #expect(partial[0].saved?.lastPathComponent == "Log converted_1.md")
        #expect(partial[1].error != nil && partial[1].saved == nil)
    }
}
