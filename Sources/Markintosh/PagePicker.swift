import MarkdownCore
import SwiftUI

struct PageRequest: Identifiable {
    let id = UUID()
    let file: URL
    var replacing: UUID?
    var pages: ClosedRange<Int>?
    var reading: PDFReading = .automatic

    var rangeText: String {
        guard let pages else { return "" }
        return pages.lowerBound == pages.upperBound ? String(pages.lowerBound) : "\(pages.lowerBound)–\(pages.upperBound)"
    }
}

struct PagePicker: View {
    @ObservedObject var workspace: Workspace
    let request: PageRequest
    @State private var count: Int?
    @State private var pages: String
    @State private var reading: PDFReading
    @State private var problem: String?
    @FocusState private var focused: Bool

    init(workspace: Workspace, request: PageRequest) {
        self.workspace = workspace
        self.request = request
        _pages = State(initialValue: request.rangeText)
        _reading = State(initialValue: request.reading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "doc.text").font(.title).foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Choose PDF pages").font(.headline)
                    Text(request.file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let count { Text("\(count) \(count == 1 ? "page" : "pages")").foregroundStyle(.secondary) }
                else if problem == nil { ProgressView().controlSize(.small) }
            }
            TextField("All pages", text: $pages)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .controlSize(.large)
                .accessibilityLabel("PDF pages")
                .onChange(of: pages) { _, _ in if count != nil { problem = nil } }
                .onSubmit(submit)
            Text(problem ?? "Enter a page or range, such as 8 or 12–20. Start at 1.")
                .font(.callout).foregroundStyle(problem == nil ? Color.secondary : Color.red)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 7) {
                Picker("Read pages", selection: $reading) {
                    Text("Automatic").tag(PDFReading.automatic)
                    Text("Text only").tag(PDFReading.textOnly)
                    Text("OCR every page").tag(PDFReading.vision)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(explanation)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 34, alignment: .topLeading)
            }
            HStack {
                Spacer()
                Button("Cancel") { workspace.pageRequest = nil }.keyboardShortcut(.cancelAction)
                Button("Convert Pages", action: submit)
                    .disabled(count == nil)
                    .buttonStyle(.borderedProminent).tint(.indigo)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 414)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            focused = true
            do { count = try await Converter.pageCount(request.file) }
            catch { problem = error.localizedDescription }
        }
    }

    private var explanation: String {
        switch reading {
        case .automatic: "Keep selectable text and use Vision for scans and large images."
        case .textOnly: "Faster for long papers. Skips scans and text in images."
        case .vision: "Vision reads each page as an image. Use this if copying text from the PDF gives the wrong words."
        }
    }

    private func submit() {
        guard let count else { return }
        let range = pages.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "1-\(count)" : pages
        do { workspace.submitPages(try Input.pdfPages(range, in: request.file, total: count, reading: reading)) }
        catch { problem = error.localizedDescription }
    }
}
