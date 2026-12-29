import AppKit
import Combine
import CoreText
import MarkdownCore
import Testing
@testable import Markintosh

@MainActor
private func withWorkspace(_ test: @MainActor (Workspace, URL, NSPasteboard) async throws -> Void) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try await test(Workspace(pasteboard: board), root, board)
}

@MainActor
private func finish(_ workspace: Workspace) async throws {
    for _ in 0..<1000 where workspace.busy {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(!workspace.busy)
}

@Test @MainActor func theLatestEditsAreCopiedAndSaved() async throws {
    try await withWorkspace { workspace, root, board in
        let url = root.appendingPathComponent("潮汐.txt")
        try Data("Original".utf8).write(to: url)
        board.writeObjects([url as NSURL])
        workspace.paste()
        try await finish(workspace)
        let document = try #require(workspace.document)
        workspace.update("Edited  \n")
        #expect(workspace.edited)
        workspace.copyMarkdown()
        #expect(board.string(forType: .string) == "Edited  \n")
        #expect(!workspace.save(document, to: url))
        #expect(workspace.edited)
        #expect(try String(contentsOf: url, encoding: .utf8) == "Original")
        let destination = root.appendingPathComponent("New.md")
        #expect(workspace.save(document, to: destination))
        #expect(try String(contentsOf: destination, encoding: .utf8) == "Edited  \n")
        #expect(!workspace.edited)
    }
}

@Test @MainActor func reusingAPDFRangeKeepsEditsAndSeparatesReadingModes() async throws {
    try await withWorkspace { workspace, root, _ in
        let url = root.appendingPathComponent("Report.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 360)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        for n in 1...3 {
            context.beginPDFPage(nil)
            let line = NSAttributedString(string: "Reading \(n)", attributes: [.font: font])
            context.textPosition = CGPoint(x: 18, y: 250)
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
            context.endPDFPage()
        }
        context.closePDF()
        let first = try Input.pdfPages("2-3", in: url)
        workspace.pageRequest = PageRequest(file: url)
        workspace.submitPages(first)
        try await finish(workspace)
        let original = try #require(workspace.document)
        workspace.update("Keep these notes")
        workspace.chooseCurrentPDF()
        #expect(workspace.pageRequest?.rangeText == "2–3")
        #expect(workspace.pageRequest?.replacing == nil)
        workspace.submitPages(try Input.pdfPages("2-3", in: url, reading: .textOnly))
        try await finish(workspace)
        #expect(workspace.readyCount == 2)
        #expect(workspace.markdown == "Reading 2\n\nReading 3")
        workspace.chooseCurrentPDF()
        #expect(workspace.pageRequest?.reading == .textOnly)
        workspace.submitPages(first)
        #expect(workspace.items.count == 2)
        #expect(workspace.document?.id == original.id && workspace.edited)
        #expect(workspace.markdown == "Keep these notes")
        workspace.showGuide()
        workspace.chooseCurrentPDF()
        #expect(workspace.pageRequest == nil)
    }
}

@Test @MainActor func cancelledDiscoveryOrFailedJobCannotReplaceTheNextFile() async throws {
    try await withWorkspace { workspace, root, _ in
        let a = root.appendingPathComponent("First.txt")
        let b = root.appendingPathComponent("Second.txt")
        let empty = root.appendingPathComponent("Empty.txt")
        try Data("First".utf8).write(to: a)
        try Data("Second".utf8).write(to: b)
        try Data().write(to: empty)
        #expect(workspace.openFiles([a]))
        #expect(!workspace.openFiles([b]))
        workspace.cancel()
        #expect(!workspace.busy)
        #expect(workspace.openFiles([b]))
        try await finish(workspace)
        #expect(workspace.markdown == "Second")
        #expect(workspace.openFiles([empty]))
        try await finish(workspace)
        let failure = try #require(workspace.current)
        guard case .failed(let reason) = failure.phase else {
            Issue.record("The failed item needs an explanation in the list")
            return
        }
        #expect(reason.contains("Empty.txt"))
        #expect(workspace.readyCount == 1)
        #expect(workspace.exportItems.count == 1)
        workspace.select(try #require(workspace.items.first?.id))
        #expect(workspace.document?.source.file == b)
        #expect(workspace.markdown == "Second")
    }
}

@Test @MainActor func cancellationAfterPageOneCannotReplaceTheNextFile() async throws {
    try await withWorkspace { workspace, root, _ in
        let pdf = root.appendingPathComponent("Long.pdf")
        let small = root.appendingPathComponent("Next.txt")
        try Data("Next file".utf8).write(to: small)
        var page = CGRect(x: 0, y: 0, width: 540, height: 610)
        let pdfContext = try #require(CGContext(pdf as CFURL, mediaBox: &page, nil))
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for number in 1...150 {
            pdfContext.beginPDFPage(nil)
            let text = NSAttributedString(string: "Page number \(number)", attributes: [.font: font])
            pdfContext.textPosition = CGPoint(x: 24, y: 520)
            CTLineDraw(CTLineCreateWithAttributedString(text), pdfContext)
            pdfContext.endPDFPage()
        }
        pdfContext.closePDF()
        var observed: String?
        // Schedule cancellation from publication of the first excerpt.
        // Leave the Published setter before changing the queue.
        let observation = workspace.$excerpt.first { !$0.isEmpty }.sink { value in
            Task { @MainActor in
                observed = value
                #expect(workspace.reading != nil)
                workspace.cancel()
            }
        }
        defer { observation.cancel() }
        try #require(workspace.openFiles([pdf]))
        try await finish(workspace)
        try #require(observed == "Page number 1")
        #expect(workspace.openFiles([small]))
        try await finish(workspace)
        #expect(workspace.items.map(\.phase) == [.cancelled, .ready])
        #expect(workspace.items.first?.document == nil)
        #expect(workspace.markdown == "Next file")
        #expect(workspace.progress == nil && workspace.excerpt.isEmpty)
    }
}

@Test func literalEditorComparisonPreservesEqualLengthUnicodeChanges() {
    let prefix = "📄\u{0}Page 384\n"
    // The Kelvin sign and K compare equal in Swift and have the same
    // UTF-16 length. Reordering two combining marks also preserves length.
    for (a, b) in [("\u{212A}", "K"), ("a\u{324}\u{301}", "a\u{301}\u{324}")] {
        let text = NSMutableString(string: prefix + a) as String
        #expect(text == prefix + b)
        #expect(text.utf16.count == (prefix + b).utf16.count)
        #expect(text.exactlyMatches(prefix + a))
        #expect(!text.exactlyMatches(prefix + b))
    }
}

@Test @MainActor func decomposedEditsRemainUnsavedUntilTheirExactBytesAreSaved() async throws {
    try await withWorkspace { workspace, root, board in
        let file = root.appendingPathComponent("Original.txt")
        try Data("Café".utf8).write(to: file)
        #expect(workspace.openFiles([file]))
        try await finish(workspace)
        let changed = "Cafe\u{301}"
        workspace.update(changed)
        #expect(workspace.edited)
        workspace.copyMarkdown()
        #expect(changed.exactlyMatches(board.string(forType: .string)))
        let target = root.appendingPathComponent("Changed.md")
        #expect(workspace.save(workspace.exportItems, to: target))
        #expect(try Data(contentsOf: target) == Data(changed.utf8))
        #expect(!workspace.edited)
        workspace.update("Café")
        #expect(workspace.edited)
    }
}

@Test @MainActor func reopeningAChangedFileRespectsExistingEdits() async throws {
    try await withWorkspace { workspace, root, _ in
        let file = root.appendingPathComponent("Report.txt")
        try Data("First".utf8).write(to: file)
        #expect(workspace.openFiles([file]))
        try await finish(workspace)
        try Data("Second".utf8).write(to: file, options: .atomic)
        #expect(workspace.openFiles([file]))
        try await finish(workspace)
        #expect(workspace.items.count == 1 && workspace.markdown == "Second")
        workspace.update("Unsaved work")
        try Data("Third".utf8).write(to: file, options: .atomic)
        #expect(workspace.openFiles([file]))
        try await finish(workspace)
        #expect(workspace.edited && workspace.markdown == "Unsaved work")
        #expect(workspace.items.count == 1)
    }
}

@Test @MainActor func screenshotBudgetCountsAllRetainedImages() {
    let data = Data(repeating: 0, count: 1_048_576)
    let queue = Array(repeating: QueueItem(input: .screenshot(data)), count: 120)
    #expect(Workspace.canRetain(8 * 1_048_576, alongside: queue))
    #expect(!Workspace.canRetain(8 * 1_048_576 + 1, alongside: queue))
}

@Test @MainActor func oldSaveRequestCannotWriteTheNextFile() async throws {
    try await withWorkspace { workspace, root, _ in
        let first = root.appendingPathComponent("Report.txt")
        let second = root.appendingPathComponent("Results.txt")
        let destination = root.appendingPathComponent("Export.md")
        try Data("First document".utf8).write(to: first)
        try Data("Second document".utf8).write(to: second)
        try Data("Already here".utf8).write(to: destination)
        #expect(workspace.openFiles([first]))
        try await finish(workspace)
        let previous = try #require(workspace.document)
        #expect(workspace.openFiles([second]))
        try await finish(workspace)
        workspace.update("Edited")
        #expect(!workspace.save(previous, to: destination))
        #expect(workspace.edited)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "Already here")
    }
}

@Test @MainActor func searchIsIndependentFromTheExportSelection() async throws {
    try await withWorkspace { workspace, root, board in
        let first = root.appendingPathComponent("January.txt")
        let second = root.appendingPathComponent("February.txt")
        try Data("München".utf8).write(to: first)
        try Data("Bristol".utf8).write(to: second)
        #expect(workspace.openFiles([first, second]))
        try await finish(workspace)
        let a = try #require(workspace.items.first)
        let b = try #require(workspace.items.last)
        workspace.update("München and a correction")
        workspace.select(b.id)
        workspace.query = "bristol"
        workspace.query = "MÜNCHEN"
        for _ in 0..<500 where workspace.searching { try await Task.sleep(for: .milliseconds(5)) }
        #expect(workspace.results.map(\.id) == [a.id])
        #expect(workspace.checkedCount == 2)
        workspace.copyChecked()
        #expect(board.string(forType: .string) == "# January.txt\n\nMünchen and a correction\n\n# February.txt\n\nBristol")
        workspace.check(.matching)
        workspace.copyChecked()
        #expect(board.string(forType: .string) == "München and a correction")
        workspace.query = ""
        workspace.select(a.id)
        #expect(workspace.markdown == "München and a correction")
        #expect(workspace.edited)
        #expect(workspace.checkedCount == 1)
        #expect(!workspace.save(workspace.exportItems, to: second))
        #expect(try String(contentsOf: second, encoding: .utf8) == "Bristol")
        workspace.problem = nil
        workspace.check(.none)
        workspace.copyChecked()
        #expect(workspace.problem != nil)
        #expect(board.string(forType: .string) == "München and a correction")
    }
}

@Test @MainActor func pausedFolderCanBeCancelledAndRetriedWithoutLosingEdits() async throws {
    try await withWorkspace { workspace, root, _ in
        let first = root.appendingPathComponent("One.txt")
        let other = root.appendingPathComponent("Two.txt")
        try Data("First".utf8).write(to: first)
        try Data().write(to: other)
        #expect(workspace.openFiles([first]))
        try await finish(workspace)
        workspace.update("Keep these edits")
        workspace.pauseOrResume()
        #expect(workspace.openFiles([root]))
        try await finish(workspace)
        #expect(workspace.paused && workspace.hasPending)
        #expect(workspace.items.count == 2)
        #expect(workspace.items.first?.edited == true)
        workspace.cancel()
        #expect(!workspace.busy)
        #expect(workspace.items.last?.phase == .cancelled)
        workspace.retry()
        try await finish(workspace)
        #expect(workspace.items.last?.phase.retryable == true)
        try Data("Recovered file".utf8).write(to: other)
        workspace.retry()
        try await finish(workspace)
        #expect(workspace.items.map(\.text) == ["Keep these edits", "Recovered file"])
        #expect(workspace.readyCount == 2)
        workspace.remove(try #require(workspace.items.last?.id))
        #expect(!workspace.batch)
        #expect(workspace.edited)
        #expect(workspace.markdown == "Keep these edits")
    }
}

@Test @MainActor func exportSnapshotDoesNotIncludeLaterFilesOrEraseFurtherEdits() async throws {
    try await withWorkspace { workspace, root, _ in
        let a = root.appendingPathComponent("One.txt")
        let b = root.appendingPathComponent("Two.txt")
        try Data("First".utf8).write(to: a)
        try Data("Second".utf8).write(to: b)
        #expect(workspace.openFiles([a]))
        try await finish(workspace)
        workspace.update("Just edited")
        let saved = workspace.exportItems
        workspace.update("An even newer edit")
        #expect(workspace.openFiles([b]))
        try await finish(workspace)
        await workspace.saveSeparate(saved, to: .folder(root))
        try #require(workspace.items.count == 2)
        #expect(workspace.items[0].edited)
        #expect(workspace.items[0].text == "An even newer edit")
        #expect(workspace.items[0].savedText == "Just edited")
        #expect(workspace.items[1].savedAt == nil)
        #expect(try String(contentsOf: root.appendingPathComponent("One.md"), encoding: .utf8) == "Just edited")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Two.md").path))
        let combined = root.appendingPathComponent("Both.md")
        await workspace.saveInBackground(workspace.exportItems, to: combined)
        #expect(!workspace.saving && workspace.problem == nil)
        #expect(!workspace.editsExist)
        try #require(workspace.exportItems.count == 2)
        await workspace.saveInBackground([workspace.exportItems[1]], to: combined)
        #expect(!workspace.saving && workspace.problem == nil)
        workspace.check(.unsaved)
        #expect(workspace.exportItems.map(\.text) == ["An even newer edit"])
        #expect(workspace.editsExist)
        #expect(try String(contentsOf: combined, encoding: .utf8) == "Second")
    }
}

@Test @MainActor func removingAFileInvalidatesAnOldSavePanel() async throws {
    try await withWorkspace { workspace, root, _ in
        let a = root.appendingPathComponent("One.txt")
        try Data("First".utf8).write(to: a)
        #expect(workspace.openFiles([a]))
        try await finish(workspace)
        let outputs = workspace.exportItems
        workspace.remove(try #require(workspace.selection))
        let target = root.appendingPathComponent("Stale.md")
        #expect(!workspace.save(outputs, to: target))
        #expect(!FileManager.default.fileExists(atPath: target.path))
        await workspace.saveInBackground(outputs, to: target)
        #expect(!FileManager.default.fileExists(atPath: target.path))
        await workspace.saveSeparate(outputs, to: .folder(root))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("One.md").path))
    }
}

@Test @MainActor func replacingAnExportWithDifferentCapitalisationRestoresDirtyState() async throws {
    try await withWorkspace { workspace, root, _ in
        let first = root.appendingPathComponent("One.txt")
        let second = root.appendingPathComponent("Two.txt")
        try Data("One".utf8).write(to: first)
        try Data("Two".utf8).write(to: second)
        try #require(workspace.openFiles([first, second]))
        try await finish(workspace)
        let a = try #require(workspace.items.first)
        let b = try #require(workspace.items.last)
        workspace.select(a.id)
        workspace.update("Edited one")
        let firstFile = root.appendingPathComponent("Report.md")
        let otherFile = root.appendingPathComponent("report.md")
        try #require(workspace.save(try #require(a.document), to: firstFile))
        let sameFile = FileManager.default.fileExists(atPath: otherFile.path)
        workspace.select(b.id)
        try #require(workspace.save(try #require(b.document), to: otherFile))
        let updated = try #require(workspace.items.first)
        #expect(updated.text == "Edited one")
        #expect(updated.edited == sameFile)
        #expect((updated.savedAt == nil) == sameFile)
        #expect(workspace.editsExist == sameFile)
        #expect(try String(contentsOf: firstFile, encoding: .utf8) == (sameFile ? "Two" : "Edited one"))
    }
}

@Test @MainActor func cancelledSuccessfulDiscoveryCannotChangeTheNextSelection() async throws {
    try await withWorkspace { workspace, root, _ in
        let first = root.appendingPathComponent("Earlier.txt")
        let current = root.appendingPathComponent("Current.txt")
        try Data("Earlier".utf8).write(to: first)
        try Data("Current".utf8).write(to: current)
        let lateResult = try await FileSelection.resolve([first])
        try #require(lateResult.inputs.count == 1)
        // No suspension on the main actor between queuing, cancelling and
        // opening the new file. Deliver a real, already successful result.
        let delivery = Task { @MainActor in workspace.finishDiscovery(lateResult) }
        delivery.cancel()
        try #require(workspace.openFiles([current]))
        await delivery.value
        try await finish(workspace)
        #expect(workspace.items.map(\.input.file) == [current])
        #expect(workspace.current?.input.file == current)
        #expect(workspace.markdown == "Current")
        #expect(workspace.problem == nil)
    }
}
