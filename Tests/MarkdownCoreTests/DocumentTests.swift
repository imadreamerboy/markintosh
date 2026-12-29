import Foundation
import Testing
@testable import MarkdownCore

func inScratch(_ test: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try test(directory)
}

@Test func validatesLocalFiles() throws {
    try inScratch { directory in
        let file = directory.appendingPathComponent("Zoë's summary.txt")
        try Data("test".utf8).write(to: file)
        #expect(try Input.select([file]).name == "Zoë's summary.txt")
        var remote = try #require(URLComponents(url: file, resolvingAgainstBaseURL: false))
        remote.host = "elsewhere"
        let alias = try #require(remote.url)
        #expect(alias.path == file.path)
        #expect(throws: ConversionError.self) { try Input.select([alias]) }
        for urls in [[], [directory], [file, file], [URL(string: "https://example.org/a.pdf")!],
                     [directory.appendingPathComponent("absent.pdf")]] {
            #expect(throws: Error.self) { try Input.select(urls) }
        }
        let folder = directory.appendingPathComponent("folder.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(throws: Error.self) { try Input.select([folder]) }
    }
}

@Test func savingCannotChangeTheOriginal() throws {
    try inScratch { directory in
        let file = directory.appendingPathComponent("Tide.md")
        let symlink = directory.appendingPathComponent("Symlink.md")
        let hardlink = directory.appendingPathComponent("Hardlink.md")
        try Data("old".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: file)
        try FileManager.default.linkItem(at: file, to: hardlink)
        let document = Document(source: try Input.select([file]), markdown: "  Zürich  \n\n")
        #expect(document.source.suggestedName == "Tide converted.md")
        for destination in [file, symlink, hardlink, directory] {
            #expect(throws: Error.self) { try document.save(to: destination) }
        }
        let result = directory.appendingPathComponent("Result.md")
        try Data("previous".utf8).write(to: result)
        try document.save(to: result)
        #expect(try Data(contentsOf: result) == Data(document.markdown.utf8))
        #expect(try Data(contentsOf: file) == Data("old".utf8))
    }
}

@Test func failedReplacementLeavesThePreviousExportIntact() throws {
    try inScratch { directory in
        let destination = directory.appendingPathComponent("prior.md")
        let prior = Data("previous notes".utf8)
        try prior.write(to: destination)
        let content = "replacement"
        var attempted = false
        do {
            try Document.write(content, to: destination, sources: [], documents: []) { data, url, options in
                attempted = true
                #expect(data == Data(content.utf8))
                #expect(options.contains(.atomic))
                #expect(try Data(contentsOf: url) == prior)
                throw CocoaError(.fileWriteOutOfSpace)
            }
            Issue.record("The simulated write error must reach the caller")
        } catch let error as CocoaError {
            #expect(error.code == .fileWriteOutOfSpace)
        }
        #expect(attempted)
        #expect(try Data(contentsOf: destination) == prior)
    }
}

@Test func replacedInputCannotBeReviewedOrSavedOverByMistake() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("Source.md")
    let moved = root.appendingPathComponent("Renamed.md")
    try Data("Original".utf8).write(to: file)
    let document = try await Converter.convert(.file(file))
    try document.checkSource()
    try FileManager.default.moveItem(at: file, to: moved)
    try Data("Replacement".utf8).write(to: file)
    #expect(throws: ConversionError.self) { try document.checkSource() }
    for destination in [file, moved] {
        #expect(throws: ConversionError.self) { try document.save(to: destination, edits: "Edited") }
    }
    #expect(try String(contentsOf: file, encoding: .utf8) == "Replacement")
    #expect(try String(contentsOf: moved, encoding: .utf8) == "Original")
}

@Test func anEmptyGridIsNotAConversion() throws {
    #expect(try Markdown.table([["", ""], ["  ", "\t"]]) == "")
}
