import MarkdownCore
import PDFKit
import SwiftUI

/// Keep typed and pasted Markdown literal in both editors.
@MainActor
func markdownEditor(label: String, size: CGFloat, inset: NSSize) -> (NSScrollView, NSTextView) {
    let scroll = NSTextView.scrollableTextView()
    let editor = scroll.documentView as! NSTextView
    editor.isEditable = true
    editor.isSelectable = true
    editor.isRichText = false
    editor.isAutomaticLinkDetectionEnabled = false
    editor.usesFindBar = true
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.layoutManager?.allowsNonContiguousLayout = true
    editor.allowsUndo = true
    editor.font = .monospacedSystemFont(ofSize: size, weight: .regular)
    editor.textColor = .textColor
    editor.textContainerInset = inset
    editor.setAccessibilityLabel(label)
    scroll.hasHorizontalScroller = false
    return (scroll, editor)
}

struct MarkdownView: NSViewRepresentable {
    @ObservedObject var workspace: Workspace
    let documentID: UUID

    @MainActor
    final class Coordinator: NSObject, @MainActor NSTextStorageDelegate, NSTextViewDelegate {
        let workspace: Workspace
        let documentID: UUID
        init(_ workspace: Workspace, id: UUID) {
            self.workspace = workspace
            documentID = id
        }

        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                         range: NSRange, changeInLength delta: Int) {
            guard documentID == workspace.document?.id, storage === workspace.editor?.textStorage,
                  mask.contains(.editedCharacters) else { return }
            let value = storage.string
            guard !value.exactlyMatches(workspace.markdown) else { return }
            workspace.update(value, edit: NSRange(location: range.location, length: range.length - delta),
                             delta: delta)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView, editor === workspace.editor,
                  editor.window?.firstResponder === editor, workspace.document?.id == documentID else { return }
            workspace.followSelection(at: editor.selectedRange().location)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(workspace, id: documentID) }

    func makeNSView(context: Context) -> NSScrollView {
        let (scroll, editor) = markdownEditor(label: "Markdown", size: 14, inset: NSSize(width: 19, height: 20))
        editor.string = workspace.markdown
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.delegate = context.coordinator
        editor.textStorage?.delegate = context.coordinator
        workspace.editor = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // WorkspaceView keys this editor by document ID. Later changes,
        // including Restore and Replace Page, go through its text storage.
        // Avoid comparing or rewriting the entire document at every redraw.
    }
}

/// A bounded, on-demand image of the selected page, independent of the OCR
/// output. Rasterising also keeps links and other document actions inactive.
struct PageImage: Sendable {
    let image: CGImage
    let count: Int

    @concurrent static func read(_ document: Document, index: Int) async throws -> PageImage {
        try document.checkSource()
        let page = try await read(document.source, index: index)
        try document.checkSource()
        return page
    }

    @concurrent static func read(_ source: Input, index: Int) async throws -> PageImage {
        let missing = ConversionError("Couldn’t display this page. Check the original file in Finder.")
        let size = 2400
        if let file = source.file, source.isPDF {
            guard let pdf = PDFDocument(url: file), index >= 0,
                  index < (source.pages?.count ?? pdf.pageCount),
                  let page = pdf.page(at: source.pageNumber(index) - 1) else { throw missing }
            let thumbnail = page.thumbnail(of: NSSize(width: size, height: size), for: .cropBox)
            guard let image = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { throw missing }
            return PageImage(image: image, count: pdf.pageCount)
        }
        let sourceImage: CGImageSource?
        switch source {
        case .file(let url): sourceImage = CGImageSourceCreateWithURL(url as CFURL, nil)
        case .screenshot(let png): sourceImage = CGImageSourceCreateWithData(png as CFData, nil)
        case .section: throw missing
        }
        guard let sourceImage else { throw missing }
        let isTIFF = CGImageSourceGetType(sourceImage) as String? == "public.tiff"
        let count = isTIFF ? CGImageSourceGetCount(sourceImage) : 1
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: size,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard index >= 0, index < count,
              let image = CGImageSourceCreateThumbnailAtIndex(sourceImage, index, options as CFDictionary)
        else { throw missing }
        return PageImage(image: image, count: count)
    }
}

struct OriginalView: View {
    @ObservedObject var workspace: Workspace
    let document: Document
    @State private var page: PageImage?
    @State private var enlarged = false
    @State private var reviewing = false
    @State private var error: String?
    private var index: Int { workspace.current?.page ?? 0 }
    private var pageNumber: Int { document.source.pageNumber(index) }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let page {
                    ScanView(page: page, enlarged: enlarged, index: pageNumber - 1)
                } else if let error {
                    Text(error).multilineTextAlignment(.center).padding(24)
                } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .underPageBackgroundColor))
            Divider()
            HStack(spacing: 6) {
                PageStepper(workspace: workspace, document: document)
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    Button("Reread…", systemImage: "text.viewfinder") { reviewing = true }
                        .labelStyle(.titleAndIcon).fixedSize()
                    Button("Read Page Again…", systemImage: "text.viewfinder") { reviewing = true }
                }
                .disabled(page == nil)
                .accessibilityLabel("Read Page Again…")
                .help("Read this page again with Apple Vision and compare the result")
                Button(enlarged ? "Fit Page" : "Zoom In",
                       systemImage: enlarged ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass") {
                    enlarged.toggle()
                }
                .disabled(page == nil)
                .help(enlarged ? "Fit page" : "Zoom in")
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .padding(.horizontal, 10).frame(height: 40)
        }
        .onAppear { workspace.showPage(index) }
        .task(id: index) {
            let requested = index
            page = nil
            error = nil
            do {
                let next = try await PageImage.read(document, index: requested)
                guard !Task.isCancelled, requested == index else { return }
                page = next
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .sheet(isPresented: $reviewing) {
            if let page {
                PageReview(workspace: workspace, document: document, page: page, index: index)
            }
        }
    }
}

struct PageStepper: View {
    @ObservedObject var workspace: Workspace
    let document: Document
    @State private var number = ""
    @FocusState private var editingNumber: Bool

    private var index: Int { workspace.current?.page ?? 0 }
    private var count: Int { document.pageRanges.count }
    private var pageNumber: Int { document.source.pageNumber(index) }
    private var first: Int { document.source.pageNumber(0) }
    private var last: Int { document.source.pageNumber(count - 1) }

    var body: some View {
        HStack(spacing: 6) {
            if count > 1 {
                Button("Previous Page", systemImage: "chevron.left") { workspace.showPage(index - 1) }
                    .disabled(index == 0)
                TextField("Page", text: $number)
                    .multilineTextAlignment(.center).monospacedDigit()
                    .frame(width: last > 999 ? 54 : 40)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Go to page")
                    .help("Go to page (⌘G)")
                    .focused($editingNumber)
                    .onSubmit { go() }
                    .onChange(of: editingNumber) { _, focused in
                        if !focused { number = String(pageNumber) }
                    }
                Text(first == 1 ? "of \(last)" : "(\(first)–\(last))").foregroundStyle(.secondary).monospacedDigit()
                Button("Next Page", systemImage: "chevron.right") { workspace.showPage(index + 1) }
                    .disabled(index + 1 >= count)
            } else {
                Text(document.source.pages == nil ? "Original" : "Page \(pageNumber)").foregroundStyle(.secondary)
            }
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .onChange(of: index, initial: true) { _, _ in number = String(pageNumber) }
        .onChange(of: workspace.goToPage, initial: true) { _, active in
            if active {
                number = String(pageNumber)
                editingNumber = true
                workspace.goToPage = false
            }
        }
    }

    private func go() {
        guard let page = Int(number), (first...last).contains(page) else {
            NSSound.beep()
            number = String(pageNumber)
            return
        }
        workspace.showPage(page - first)
        editingNumber = false
    }
}

struct ScanView: View {
    let page: PageImage
    let enlarged: Bool
    let index: Int

    var body: some View {
        GeometryReader { proxy in
            let width = CGFloat(page.image.width), height = CGFloat(page.image.height)
            let fit = min(proxy.size.width / width, proxy.size.height / height)
            let scale = enlarged ? fit * 2 : fit
            ScrollView([.horizontal, .vertical]) {
                Image(decorative: page.image, scale: 1)
                    .resizable()
                    .frame(width: width * scale, height: height * scale)
                    .background(.white)
                    .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
            }
            .id(index)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Original, page \(index + 1) of \(page.count)")
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}
