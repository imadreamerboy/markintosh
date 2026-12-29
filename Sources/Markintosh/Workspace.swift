import AppKit
import Combine
import MarkdownCore
import UniformTypeIdentifiers

extension String {
    /// String equality folds canonically equivalent spellings. NSTextView
    /// offsets and the exact bytes that go to disk must not be folded.
    func exactlyMatches(_ other: String?) -> Bool {
        // NSTextStorage uses UTF-16. Walking its UTF-8 view at every
        // keystroke can take hundreds of milliseconds on a long document.
        guard let other, utf16.count == other.utf16.count else { return false }
        return (self as NSString).compare(other, options: .literal) == .orderedSame
    }
}

struct QueueItem: Identifiable {
    enum Phase: Equatable {
        case waiting, reading, ready, cancelled, failed(String)

        var retryable: Bool {
            switch self {
            case .cancelled, .failed: true
            default: false
            }
        }
    }

    let id = UUID()
    let input: Input
    var phase: Phase = .waiting
    var document: Document?
    var text = ""
    var savedText: String?
    var savedAt: URL?
    var checked = true
    var detail: String?
    var page = 0
    var pageMap: PageMap?

    var edited: Bool { document != nil && !text.exactlyMatches(savedText ?? document?.markdown) }
    var exported: Bool { !edited && savedAt != nil }
    var output: Export? { document.map { Export($0, text: text) } }
    var previewPage: String? {
        guard text.utf8.count > RenderedMarkdown.byteLimit, let pageMap,
              pageMap.spans.count > 1, pageMap.spans.indices.contains(page),
              NSMaxRange(pageMap.spans[page]) <= text.utf16.count else { return nil }
        return (text as NSString).substring(with: pageMap.spans[page])
    }
}

@MainActor
final class Workspace: NSObject, ObservableObject {
    @Published private(set) var items: [QueueItem] = []
    @Published private(set) var selection: UUID?
    @Published private(set) var reading: UUID?
    @Published private(set) var discovering = false
    @Published private(set) var paused = false
    @Published private(set) var progress: PageProgress?
    @Published private(set) var excerpt = ""
    @Published private(set) var feedback = ""
    @Published private(set) var comparing = false
    @Published private(set) var previewing = false
    @Published var problem: String?
    @Published private var hideFiles = false
    @Published private var pinFiles = false
    @Published var narrow = false
    @Published var query = "" { didSet { if query != oldValue { refreshSearch() } } }
    @Published private(set) var searching = false
    @Published private var matches: Set<UUID>?
    @Published var goToPage = false
    @Published var pageRequest: PageRequest?
    @Published var showingGuide = false
    @Published var saving = false

    weak var window: NSWindow?
    weak var editor: NSTextView?
    let pasteboard: NSPasteboard
    private var conversion: Task<Void, Never>?
    private var draining: Task<Void, Never>?
    private var discovery: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var closing = false
    private var lastProgress: ContinuousClock.Instant?
    var choosingFile = false

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    var busy: Bool { discovering || reading != nil }
    var current: QueueItem? { items.first { $0.id == selection } }
    var document: Document? { current?.document }
    var markdown: String { current?.text ?? "" }
    var edited: Bool { current?.edited == true }
    var editsExist: Bool { items.contains(where: \.edited) }
    var canCompare: Bool { document?.source.canPreview == true }
    var batch: Bool { items.count > 1 }
    var sidebarHidden: Bool { hideFiles || (narrow && (comparing || previewing) && !pinFiles) }
    var workingOn: String? { items.first { $0.id == reading }?.input.name }
    var hasPending: Bool { items.contains { $0.phase == .waiting } }
    var readyCount: Int { items.lazy.filter { $0.document != nil }.count }
    var checkedCount: Int { items.lazy.filter { $0.checked && $0.document != nil }.count }
    var exportItems: [Export] { items.compactMap { $0.checked ? $0.output : nil } }
    var canChangeFiles: Bool { !choosingFile && !saving && !showingGuide && pageRequest == nil && window?.attachedSheet == nil }
    var results: [QueueItem] {
        guard let matches else { return items }
        return items.filter { matches.contains($0.id) }
    }

    private func refreshSearch() {
        searchTask?.cancel()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            searching = false
            matches = nil
            return
        }
        searching = true
        searchTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(130))
                guard let records = self?.items.map({ ($0.id, $0.input.name, $0.text) }) else { return }
                let result = try await Self.search(term, in: records)
                try Task.checkCancellation()
                self?.matches = result
                self?.searching = false
            } catch is CancellationError {} catch {
                self?.searching = false
                self?.problem = error.localizedDescription
            }
        }
    }

    @concurrent nonisolated private static func search(_ term: String, in records: [(UUID, String, String)]) async throws -> Set<UUID> {
        var matches: Set<UUID> = []
        for (id, name, text) in records {
            try Task.checkCancellation()
            if name.localizedStandardContains(term) || text.localizedStandardContains(term) { matches.insert(id) }
        }
        return matches
    }

    @objc func open() { showOpenPanel(folder: false) }
    @objc func openFolder() { showOpenPanel(folder: true) }
    @objc func showGuide() {
        guard canChangeFiles else { return }
        showingGuide = true
    }

    @objc func choosePDF() {
        guard let window, canChangeFiles, !discovering else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.prompt = "Choose Pages…"
        choosingFile = true
        panel.beginSheetModal(for: window) { [weak self] response in
            self?.choosingFile = false
            if response == .OK, let url = panel.url { self?.pageRequest = PageRequest(file: url) }
        }
    }

    @objc func chooseCurrentPDF() {
        if let item = current { choosePages(for: item) }
    }

    func choosePages(for item: QueueItem) {
        guard let file = item.input.file, item.input.isPDF, canChangeFiles, !discovering else { return }
        pageRequest = PageRequest(file: file, replacing: item.phase == .reading ? item.id : nil,
                                  pages: item.input.pages, reading: item.input.reading)
    }

    func submitPages(_ input: Input) {
        guard let request = pageRequest, input.file == request.file, input.pages != nil else { return }
        pageRequest = nil
        query = ""
        if let item = items.first(where: { $0.input.file?.standardizedFileURL == input.file?.standardizedFileURL &&
                                           $0.input.pages == input.pages && $0.input.reading == input.reading }) {
            select(item.id)
            confirm("Already open · File → Reload Source")
            return
        }
        if let id = request.replacing, reading == id, let i = index(id) {
            stopConversion()
            let item = QueueItem(input: input)
            items[i] = item
            select(item.id)
            finish()
        } else if items.count < 1_000 {
            add([input])
        } else {
            problem = "Remove a file before adding more. A batch can contain up to 1,000 files."
        }
    }

    private func showOpenPanel(folder: Bool) {
        guard let window, canChangeFiles, !discovering else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = true
        if !folder { panel.allowedContentTypes = Input.extensions.compactMap { UTType(filenameExtension: $0) } }
        panel.prompt = items.isEmpty ? "Open" : "Add"
        choosingFile = true
        panel.beginSheetModal(for: window) { [weak self] response in
            self?.choosingFile = false
            if response == .OK { self?.openFiles(panel.urls) }
        }
    }

    @discardableResult
    func openFiles(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, !discovering, canChangeFiles else { return false }
        let limit = 1_000 - items.count
        let existing = Set(items.compactMap { $0.input.pages == nil ? $0.input.file?.standardizedFileURL : nil })
        discovering = true
        problem = nil
        discovery = Task { [weak self] in
            do {
                let found = try await FileSelection.resolve(urls, limit: limit, excluding: existing)
                self?.finishDiscovery(found)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.discovering = false
                self.discovery = nil
                self.problem = error.localizedDescription
            }
        }
        return true
    }

    func finishDiscovery(_ found: FileSelection) {
        // A cancelled selection can finish while a newer open owns the queue.
        guard !Task.isCancelled else { return }
        discovering = false
        discovery = nil
        if found.inputs.isEmpty, let path = found.firstDuplicate,
           let item = items.first(where: { $0.input.pages == nil && $0.input.file?.standardizedFileURL == path }) {
            query = ""
            select(item.id)
            if let document = item.document, !item.edited {
                do { try document.checkSource() }
                catch { reloadCurrent(); return }
            }
            confirm("Already open · File → Reload Source")
        } else {
            add(found.inputs)
        }
        if !found.issues.isEmpty {
            problem = found.issues.prefix(8).joined(separator: "\n")
        } else if found.skipped > 0 && !found.inputs.isEmpty {
            confirm("Skipped \(found.skipped) duplicate or unsupported files")
        }
    }

    @objc func paste() {
        if let sheet = window?.attachedSheet {
            if let field = sheet.firstResponder as? NSTextView, field.isEditable,
               let value = pasteboard.string(forType: .string) {
                field.insertText(value, replacementRange: field.selectedRange())
            }
            return
        }
        if let field = window?.firstResponder as? NSTextView, field.isFieldEditor {
            if let value = pasteboard.string(forType: .string) {
                field.insertText(value, replacementRange: field.selectedRange())
            }
            return
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                              options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            openFiles(urls)
        } else if let png = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            guard canChangeFiles, !discovering, items.count < 1_000, png.count <= 64 * 1_048_576 else {
                problem = "Finish adding files or paste a smaller image."
                return
            }
            guard Self.canRetain(png.count, alongside: items) else {
                problem = "Pasted images would exceed 128 MiB. Remove one or open the image from a file."
                return
            }
            add([.screenshot(png)])
        } else if let editor, window?.firstResponder === editor, let value = pasteboard.string(forType: .string) {
            editor.insertText(value, replacementRange: editor.selectedRange())
        } else {
            problem = "Copy files in Finder or take a screenshot to the clipboard, then paste again."
        }
    }

    static func canRetain(_ bytes: Int, alongside items: [QueueItem]) -> Bool {
        let used = items.reduce(0) { total, item in
            if case .screenshot(let data) = item.input { return total + data.count }
            return total
        }
        return bytes <= 128 * 1_048_576 - used
    }

    private func add(_ inputs: [Input]) {
        let additions = inputs.map { QueueItem(input: $0) }
        guard let first = additions.first else { return }
        query = ""
        var updated = items + additions
        let groups = Dictionary(grouping: updated.indices, by: { updated[$0].input.name })
        for indices in groups.values where indices.count > 1 {
            for (position, index) in indices.enumerated() {
                let parent = updated[index].input.file?.deletingLastPathComponent().lastPathComponent
                updated[index].detail = parent.map { "\($0) · \(position + 1)" } ?? "Image \(position + 1)"
            }
        }
        items = updated
        if reading == nil || selection == nil { select(first.id) }
        if batch { hideFiles = false }
        startNext()
    }

    func select(_ id: UUID) {
        guard id != selection, items.contains(where: { $0.id == id }) else { return }
        editor?.breakUndoCoalescing()
        editor = nil
        window?.undoManager?.removeAllActions()
        selection = id
        pinFiles = false
        comparing = false
        previewing = false
        goToPage = false
        feedbackTask?.cancel()
        feedback = ""
    }

    private func startNext() {
        guard !paused, reading == nil, let index = items.firstIndex(where: { $0.phase == .waiting }) else { return }
        let item = items[index]
        reading = item.id
        items[index].phase = .reading
        progress = nil
        lastProgress = nil
        excerpt = ""
        let previous = draining
        draining = nil
        conversion = Task { [weak self] in
            do {
                // A cancelled system request can still own its image buffers.
                // Keep cancellation immediate in the UI, but wait for those
                // buffers to be released before starting another conversion.
                await previous?.value
                try Task.checkCancellation()
                let result = try await Converter.convert(item.input) { [weak self] value in
                    await self?.report(value, for: item.id)
                }
                guard let self, !Task.isCancelled, self.reading == item.id,
                      let i = self.index(item.id) else { return }
                let bytes = self.items.reduce(0) { $0 + $1.text.utf8.count }
                guard bytes + result.markdown.utf8.count <= 128 * 1_048_576 else {
                    throw ConversionError("The open results use too much memory. Remove saved files, then retry.")
                }
                var ready = self.items[i]
                ready.document = result
                ready.text = result.markdown
                ready.phase = .ready
                if !result.pageRanges.isEmpty { ready.pageMap = PageMap(result.pageRanges) }
                self.items[i] = ready
                if !self.query.isEmpty { self.refreshSearch() }
                self.finish()
                if self.reading == nil { self.announce("Markdown ready") }
            } catch {
                guard let self, !Task.isCancelled, self.reading == item.id,
                      let i = self.index(item.id) else { return }
                self.items[i].phase = .failed(error.localizedDescription)
                self.finish()
                self.announce("Couldn’t read \(item.input.name)")
            }
        }
    }

    private func report(_ value: PageProgress, for id: UUID) {
        guard reading == id, !Task.isCancelled else { return }
        if let text = value.firstText { excerpt = text }
        let now = ContinuousClock.now
        if let lastProgress, value.firstText == nil, value.current != value.total,
           value.startingVision == progress?.startingVision,
           lastProgress.duration(to: now) < .milliseconds(50) { return }
        lastProgress = now
        progress = value
    }

    private func finish() {
        reading = nil
        progress = nil
        excerpt = ""
        conversion = nil
        if !hasPending { paused = false }
        startNext()
    }

    @objc func pauseOrResume() {
        paused.toggle()
        if !paused { startNext() }
    }

    func stopAdding() {
        discovery?.cancel()
        discovery = nil
        discovering = false
    }

    private func stopConversion() {
        guard let conversion else { return }
        conversion.cancel()
        draining = conversion
    }

    @objc func cancel() {
        stopAdding()
        stopConversion()
        for i in items.indices where items[i].phase == .waiting || items[i].phase == .reading {
            items[i].phase = .cancelled
        }
        paused = false
        finish()
        announce("Conversion cancelled")
    }

    func skip() {
        guard let reading, let i = index(reading) else { return }
        stopConversion()
        items[i].phase = .cancelled
        finish()
    }

    func retry(_ id: UUID? = nil) {
        for i in items.indices where items[i].phase.retryable && (id == nil || items[i].id == id) {
            items[i].phase = .waiting
        }
        paused = false
        startNext()
    }

    func index(_ id: UUID) -> Int? { items.firstIndex { $0.id == id } }

    func toggleChecked(_ id: UUID) {
        guard let i = index(id), items[i].document != nil else { return }
        items[i].checked.toggle()
    }

    enum Choice { case all, none, matching, unsaved }

    func check(_ choice: Choice) {
        guard choice != .matching || !searching else { return }
        let matches = Set(results.map(\.id))
        var next = items
        for i in next.indices {
            switch choice {
            case .all: next[i].checked = true
            case .none: next[i].checked = false
            case .matching: next[i].checked = matches.contains(next[i].id)
            case .unsaved: next[i].checked = !next[i].exported
            }
        }
        items = next
    }

    func remove(_ id: UUID) {
        guard canChangeFiles, let i = index(id), confirmRemoval([items[i]]) else { return }
        let wasReading = reading == id
        if wasReading { stopConversion() }
        items.remove(at: i)
        if selection == id {
            if items.isEmpty {
                selection = nil
                comparing = false
                previewing = false
            } else {
                select(items[min(i, items.count - 1)].id)
            }
        }
        if wasReading { finish() }
        if !hasPending { paused = false }
        if !batch { query = "" }
        window?.isDocumentEdited = editsExist
    }

    @objc func removeCurrent() {
        if let selection { remove(selection) }
    }

    @objc func reloadCurrent() {
        guard canChangeFiles, let selection, let i = index(selection), items[i].input.file != nil,
              items[i].phase != .reading, confirmRemoval([items[i]]) else { return }
        var replacement = QueueItem(input: items[i].input)
        replacement.detail = items[i].detail
        replacement.checked = items[i].checked
        items[i] = replacement
        select(replacement.id)
        window?.isDocumentEdited = editsExist
        if !query.isEmpty { refreshSearch() }
        startNext()
    }

    @objc func reset() {
        guard canChangeFiles, confirmRemoval(items) else { return }
        cancel()
        items = []
        comparing = false
        previewing = false
        goToPage = false
        selection = nil
        query = ""
        feedback = ""
        problem = nil
        window?.undoManager?.removeAllActions()
        window?.isDocumentEdited = false
    }

    @objc func toggleSidebar() {
        if sidebarHidden {
            hideFiles = false
            pinFiles = narrow && (comparing || previewing)
        } else {
            hideFiles = true
            pinFiles = false
        }
    }

    @objc func toggleOriginal() {
        guard canCompare else { return }
        comparing.toggle()
        previewing = false
    }

    @objc func togglePreview() {
        guard document != nil else { return }
        previewing.toggle()
        comparing = false
    }

    @objc func jump() {
        guard canCompare else { return }
        if !previewing || current?.previewPage == nil {
            comparing = true
            previewing = false
        }
        goToPage = true
    }

    func followSelection(at position: Int) {
        guard let selection, let i = index(selection), let map = items[i].pageMap,
              let page = map.spans.lastIndex(where: { $0.location <= position && $0.length > 0 }),
              items[i].page != page else { return }
        items[i].page = page
    }

    func showPage(_ index: Int) {
        guard let selection, let i = self.index(selection), let doc = items[i].document,
              doc.pageRanges.indices.contains(index) else { return }
        if items[i].page != index { items[i].page = index }
        guard let editor, let position = items[i].pageMap?.spans[index].location,
              position <= editor.string.utf16.count else { return }
        let target = NSRange(location: position, length: position < editor.string.utf16.count ? 1 : 0)
        editor.scrollRangeToVisible(target)
        if target.length > 0, let layout = editor.layoutManager, let container = editor.textContainer {
            let glyphs = layout.glyphRange(forCharacterRange: target, actualCharacterRange: nil)
            let line = layout.boundingRect(forGlyphRange: glyphs, in: container)
            editor.scroll(NSPoint(x: 0, y: max(0, line.minY + editor.textContainerOrigin.y - 12)))
        }
    }

    func nextIssue() {
        guard let item = current, let pages = item.document?.reviewPages, let first = pages.first else { return }
        let page = comparing ? (pages.first { $0 > item.page } ?? first) : first
        previewing = false
        comparing = true
        showPage(page)
    }

    func update(_ text: String, edit: NSRange? = nil, delta: Int = 0) {
        guard let selection, let i = index(selection), let doc = items[i].document else { return }
        var item = items[i]
        if !doc.pageRanges.isEmpty {
            if text.exactlyMatches(doc.markdown) { item.pageMap = PageMap(doc.pageRanges) }
            else if let edit, var map = item.pageMap, map.record(edit, delta: delta) { item.pageMap = map }
            else { item.pageMap = nil }
        }
        item.text = text
        items[i] = item
        if !query.isEmpty { refreshSearch() }
        window?.isDocumentEdited = editsExist
    }

    @discardableResult
    func applyPage(_ page: Int, text: String, documentID: UUID) -> Bool {
        guard let item = current, var map = item.pageMap,
              let change = map.replacement(for: page, with: text),
              replacePage(page, documentID: documentID, range: change.range, with: change.text, map: map)
        else { return false }
        confirm("Updated page \(item.input.pageNumber(page))")
        return true
    }

    /// Filling a blank page inserts separators as well as text. A plain
    /// editor redo cannot tell which page owns them. Keep the two maps in
    /// the same undo action as the changed substring.
    @discardableResult
    private func replacePage(_ page: Int, documentID: UUID, range: NSRange, with replacement: String,
                             map: PageMap) -> Bool {
        guard let selection, let i = index(selection), items[i].document?.id == documentID,
              let before = items[i].pageMap, let editor, let storage = editor.textStorage,
              let undo = editor.undoManager, undo.isUndoRegistrationEnabled,
              editor.string.exactlyMatches(items[i].text),
              let old = Range(range, in: items[i].text) else { return false }
        let previous = String(items[i].text[old])
        let inserted = NSRange(location: range.location, length: replacement.utf16.count)
        editor.breakUndoCoalescing()
        undo.disableUndoRegistration()
        let allowed = editor.shouldChangeText(in: range, replacementString: replacement)
        if allowed {
            storage.replaceCharacters(in: range, with: replacement)
            editor.didChangeText()
        }
        undo.enableUndoRegistration()
        guard allowed, editor.string.exactlyMatches(items[i].text) else { return false }
        items[i].pageMap = map
        undo.registerUndo(withTarget: self) { workspace in
            workspace.replacePage(page, documentID: documentID, range: inserted, with: previous, map: before)
        }
        undo.setActionName("Replace Page")
        editor.breakUndoCoalescing()
        showPage(page)
        return true
    }

    @objc func restore() {
        guard let editor, let document, !document.markdown.exactlyMatches(markdown) else { return }
        editor.insertText(document.markdown, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    }

    func markSaved(_ results: [(Export, URL)]) {
        guard !results.isEmpty else { return }
        var saved: [UUID: (URL, String)] = [:], resolved: [URL: URL] = [:]
        for (output, url) in results {
            let path = resolved[url] ?? url.standardizedFileURL.resolvingSymlinksInPath()
            resolved[url] = path
            saved[output.document.id] = (path, output.text)
        }
        let overwritten = Set(resolved.values)
        // A combined save can replace an earlier export owned by another
        // item. Resolve only possible case variants on disk, once per URL.
        func key(_ url: URL) -> String {
            url.path.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
        let aliases = Dictionary(grouping: overwritten, by: key)
        var replaced: [URL: Bool] = [:]
        func didReplace(_ url: URL) -> Bool {
            if overwritten.contains(url) { return true }
            if let result = replaced[url] { return result }
            let result = aliases[key(url)]?.contains { Document.sameFile(url, $0) } == true
            replaced[url] = result
            return result
        }
        var updated = items
        for i in updated.indices {
            guard let id = updated[i].document?.id else { continue }
            if let (url, text) = saved[id] {
                updated[i].savedAt = url
                updated[i].savedText = text
            } else if let url = updated[i].savedAt, didReplace(url) {
                updated[i].savedAt = nil
                updated[i].savedText = nil
            }
        }
        items = updated
        window?.isDocumentEdited = editsExist
    }

    func confirm(_ text: String) {
        feedbackTask?.cancel()
        feedback = text
        announce(text)
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.feedback = "" }
        }
    }

    func announce(_ text: String) {
        guard let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func mayReplace() -> Bool { canChangeFiles && (closing || confirmRemoval(items)) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        closing = mayReplace()
        return closing
    }
}
