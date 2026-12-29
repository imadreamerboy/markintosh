import AppKit
import MarkdownCore
import UniformTypeIdentifiers

/// Freeze both the chosen text and the full set of protected source paths.
private struct SaveJob: Sendable {
    let outputs: [Export]
    let sources: [Input]
    let documents: [Document]

    func write(to url: URL) throws {
        try Document.write(Export.combined(outputs), to: url, sources: sources, documents: documents)
    }

    @concurrent func perform(to url: URL) async throws {
        try write(to: url)
    }
}

extension Workspace {
    @objc func copyMarkdown() {
        guard document != nil else { return }
        copy(markdown)
    }

    @objc func copyChecked() {
        do { copy(try Export.combined(exportItems)) }
        catch { problem = error.localizedDescription }
    }

    func copy(_ text: String) {
        pasteboard.clearContents()
        if pasteboard.setString(text, forType: .string) {
            confirm("Copied")
        } else {
            problem = "Couldn’t copy the Markdown. Try again or save it as a file."
        }
    }

    private func savePanel(for outputs: [Export]) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = outputs.count == 1 ? "Save Markdown As" : "Combine \(outputs.count) Files"
        panel.nameFieldStringValue = outputs.count == 1 ? outputs[0].document.source.suggestedName : "Combined.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md")!]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        return panel
    }

    @objc func saveAs() {
        if let output = current?.output { presentSavePanel([output]) }
    }

    @objc func saveCombined() { presentSavePanel(exportItems) }

    private func presentSavePanel(_ outputs: [Export]) {
        guard let window, !outputs.isEmpty, canChangeFiles, !discovering else { return }
        let panel = savePanel(for: outputs)
        choosingFile = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.choosingFile = false
            guard response == .OK, let url = panel.url else { return }
            Task { await self.saveInBackground(outputs, to: url) }
        }
    }

    @objc func saveSeparate() {
        let outputs = exportItems
        guard let window, !outputs.isEmpty, canChangeFiles else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "Save \(outputs.count) Markdown \(outputs.count == 1 ? "file" : "files"). Existing files will be kept."
        choosingFile = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.choosingFile = false
            guard response == .OK, let folder = panel.url else { return }
            Task { await self.saveSeparate(outputs, to: .folder(folder)) }
        }
    }

    var canSaveBeside: Bool {
        canChangeFiles && checkedCount > 0 && !items.contains {
            $0.checked && $0.document != nil && $0.input.file == nil
        }
    }

    @objc func saveBeside() {
        guard canSaveBeside, let window else { return }
        let outputs = exportItems
        let folders = Set(outputs.compactMap { $0.document.source.file?.deletingLastPathComponent() })
        let alert = NSAlert()
        alert.messageText = outputs.count == 1
            ? "Save beside \(outputs[0].document.source.file!.lastPathComponent)?"
            : "Save \(outputs.count) Markdown files beside their originals?"
        let location = folders.count == 1 ? folders.first!.path(percentEncoded: false) : "\(folders.count) original folders"
        alert.informativeText = "New files will be added to \(location). Existing files will be kept."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        choosingFile = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.choosingFile = false
            guard response == .alertFirstButtonReturn else { return }
            Task { await self.saveSeparate(outputs, to: .besideOriginals) }
        }
    }

    @discardableResult
    func save(_ document: Document, to url: URL) -> Bool {
        guard document.id == self.document?.id else {
            problem = "The open document has changed. Choose Save As again."
            return false
        }
        return save([Export(document, text: markdown)], to: url)
    }

    private func validate(_ outputs: [Export]) throws {
        let open = Set(items.compactMap { $0.document?.id })
        guard !outputs.isEmpty, outputs.allSatisfy({ open.contains($0.document.id) }) else {
            throw ConversionError("The selection has changed. Choose the documents again.")
        }
    }

    private func job(for outputs: [Export]) throws -> SaveJob {
        guard !discovering else { throw ConversionError("Wait for the folder to finish opening, then save again.") }
        try validate(outputs)
        return SaveJob(outputs: outputs, sources: items.map(\.input), documents: items.compactMap(\.document))
    }

    func saveInBackground(_ outputs: [Export], to url: URL) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await job(for: outputs).perform(to: url)
            markSaved(outputs.map { ($0, url) })
            confirm("Saved \(url.lastPathComponent)")
        } catch { problem = error.localizedDescription }
    }

    /// Only the synchronous should-close prompt needs to wait for disk I/O.
    @discardableResult
    func save(_ outputs: [Export], to url: URL) -> Bool {
        do {
            try job(for: outputs).write(to: url)
            markSaved(outputs.map { ($0, url) })
            confirm("Saved \(url.lastPathComponent)")
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func saveSeparate(_ outputs: [Export], to destination: Export.Destination) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try validate(outputs)
            let reports = try await Export.separate(outputs, to: destination)
            let errors = reports.compactMap(\.error)
            markSaved(zip(outputs, reports).compactMap { output, report in report.saved.map { (output, $0) } })
            let count = reports.count - errors.count
            let whereSaved = switch destination {
            case .folder(let folder): "in \(folder.lastPathComponent)"
            case .besideOriginals: count == 1 ? "beside the original" : "beside their originals"
            }
            let summary = "Saved \(count) \(count == 1 ? "file" : "files") \(whereSaved)"
            if errors.isEmpty { confirm(summary) }
            else {
                problem = "\(summary). \(errors.count) couldn’t be saved.\n\n" + errors.prefix(8).joined(separator: "\n")
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    func confirmRemoval(_ removing: [QueueItem]) -> Bool {
        let edits = removing.filter(\.edited).compactMap(\.output)
        guard !edits.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = edits.count == 1
            ? "Save your changes to \(edits[0].document.source.suggestedName)?"
            : "Save your changes to \(edits.count) files?"
        alert.informativeText = edits.count == 1
            ? "Your edits will be lost if you don’t save them."
            : "Save one Markdown file with all edited documents. To save them separately, cancel and use Save Files."
        alert.addButton(withTitle: edits.count == 1 ? "Save…" : "Save Combined…")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let panel = savePanel(for: edits)
            guard panel.runModal() == .OK, let url = panel.url else { return false }
            return save(edits, to: url)
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }
}

extension Workspace: NSWindowDelegate, NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let sheet = window?.attachedSheet {
            return item.action == #selector(paste) && (sheet.firstResponder as? NSTextView)?.isEditable == true
        }
        switch item.action {
        case #selector(cancel):
            return busy || hasPending
        case #selector(open), #selector(openFolder), #selector(choosePDF):
            return !discovering && canChangeFiles
        case #selector(chooseCurrentPDF):
            return current?.input.isPDF == true && !discovering && canChangeFiles
        case #selector(reset), #selector(removeCurrent):
            return !items.isEmpty && canChangeFiles
        case #selector(reloadCurrent):
            return current?.input.file != nil && current?.phase != .reading && canChangeFiles
        case #selector(saveAs):
            return document != nil && canChangeFiles && !discovering
        case #selector(saveCombined):
            return checkedCount > 0 && batch && canChangeFiles && !discovering
        case #selector(saveBeside):
            return canSaveBeside
        case #selector(saveSeparate), #selector(copyChecked):
            return checkedCount > 0 && batch && canChangeFiles
        case #selector(copyMarkdown):
            return document != nil
        case #selector(toggleOriginal):
            item.title = comparing ? "Hide Original" : "Show Original"
            return canCompare
        case #selector(togglePreview):
            item.title = previewing ? "Hide Preview" : "Show Preview"
            return document != nil
        case #selector(jump):
            return canCompare && (document?.pageRanges.count ?? 0) > 1
        case #selector(toggleSidebar):
            item.title = sidebarHidden ? "Show Files" : "Hide Files"
            return batch
        case #selector(restore):
            return document != nil && !markdown.exactlyMatches(document?.markdown)
        default:
            return canChangeFiles
        }
    }
}
