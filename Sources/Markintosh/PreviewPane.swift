import MarkdownCore
import SwiftUI

/// Foundation parses the syntax. Only styled text and table values reach
/// the view. URLs and image sources never become interactive content.
struct RenderedMarkdown: Sendable {
    static let byteLimit = 256 * 1024
    enum Block: Sendable {
        case heading(Int, AttributedString)
        case paragraph(AttributedString, prefix: String, inset: Int, quote: Bool)
        case code(String)
        case table([[AttributedString]], header: Bool)
        case rule
    }

    var blocks: [Block] = []
    let clipped: Bool

    @concurrent static func parse(_ text: String) async throws -> Self {
        let limit = byteLimit
        let clipped = text.utf8.count > limit
        let excerpt = clipped ? String(decoding: text.utf8.prefix(limit), as: UTF8.self) : text
        var output = Self(clipped: clipped)
        let md = try AttributedString(markdown: excerpt, options: .init(
            allowsExtendedAttributes: false, interpretedSyntax: .full
        ))
        var tableID: Int?
        var rows: [[AttributedString]] = []
        var rowStart = 0

        func finishTable() {
            if !rows.isEmpty { output.blocks.append(.table(rows, header: rowStart == 0)) }
            tableID = nil
            rowStart = 0
            rows = []
        }

        for (intent, range) in md.runs[\.presentationIntent] {
            try Task.checkCancellation()
            var value = AttributedString(md[range])
            value.link = nil
            value.imageURL = nil
            value.presentationIntent = nil
            let components = intent?.components ?? []
            if let table = components.last, case .table(let columns) = table.kind, components.count >= 3,
               case .tableCell(let column) = components[0].kind {
                var row = 0
                if case .tableRow(let index) = components[1].kind { row = index }
                guard !columns.isEmpty, columns.count <= 512, columns.indices.contains(column),
                      row >= 0, row < 100_000 / columns.count else {
                    throw ConversionError("This table is too large to preview. The Markdown is still available.")
                }
                if tableID != table.identity || row - rowStart >= 48 {
                    finishTable()
                    tableID = table.identity
                    rowStart = row - row % 48
                }
                guard row >= rowStart else { continue }
                while rows.count <= row - rowStart {
                    rows.append(Array(repeating: AttributedString(), count: columns.count))
                }
                rows[row - rowStart][column] = value
                continue
            }
            if tableID != nil { finishTable() }
            switch components.first?.kind {
            case .header(let level):
                output.blocks.append(.heading(level, value))
            case .codeBlock:
                output.blocks.append(.code(String(value.characters)))
            case .thematicBreak:
                output.blocks.append(.rule)
            default:
                var prefix = "", depth = 0, quote = false
                for element in components {
                    switch element.kind {
                    case .blockQuote: quote = true
                    case .listItem(let ordinal):
                        if depth == 0 { prefix = "\(ordinal)." }
                        depth += 1
                    case .unorderedList:
                        if depth == 1 { prefix = "•" }
                    default: break
                    }
                }
                output.blocks.append(.paragraph(value, prefix: prefix, inset: max(0, depth - 1), quote: quote))
            }
        }
        finishTable()
        return output
    }
}

/// Keep large PDFs navigable without laying out thousands of SwiftUI
/// text blocks. Only the formatted pane is paged. The editor stays whole.
struct DocumentPreview: View {
    @ObservedObject var workspace: Workspace
    let item: QueueItem
    let document: Document

    var body: some View {
        if let page = item.previewPage {
            VStack(spacing: 0) {
                if page.isEmpty {
                    Text("No text on this page.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    PreviewPane(text: page).id(item.page)
                }
                Divider()
                PageStepper(workspace: workspace, document: document)
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
            }
        } else {
            PreviewPane(text: item.text)
        }
    }
}

struct PreviewPane: View {
    let text: String
    @State private var content: RenderedMarkdown?
    @State private var error: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                } else if let content {
                    ForEach(content.blocks.indices, id: \.self) { i in block(content.blocks[i]) }
                    if content.clipped {
                        Divider()
                        Text("Preview shows the first 256 KiB. Copy and save include the whole document.")
                            .foregroundStyle(.secondary)
                    }
                } else { ProgressView().frame(maxWidth: .infinity) }
            }
            .font(.system(size: 15))
            .textSelection(.enabled).padding(20)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .accessibilityLabel("Markdown preview")
        .task(id: text) {
            do {
                if content != nil { try await Task.sleep(for: .milliseconds(210)) }
                let rendered = try await RenderedMarkdown.parse(text)
                try Task.checkCancellation()
                content = rendered
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private func block(_ block: RenderedMarkdown.Block) -> some View {
        switch block {
        case .heading(let level, let value):
            Text(value).font(.system(size: level == 1 ? 25 : level == 2 ? 20 : 17, weight: .semibold))
                .padding(.top, level == 1 ? 0 : 4)
        case .paragraph(let value, let prefix, let inset, let quote):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if !prefix.isEmpty { Text(prefix).foregroundStyle(.secondary) }
                Text(value).lineSpacing(3)
            }
            .padding(.leading, CGFloat(inset * 16 + (quote ? 10 : 0)))
            .overlay(alignment: .leading) { if quote { Rectangle().fill(.secondary.opacity(0.35)).frame(width: 3) } }
        case .code(let source):
            Text(verbatim: source).font(.system(.body, design: .monospaced))
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        case .table(let rows, let header):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                    ForEach(rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(rows[row].indices, id: \.self) { col in
                                Text(rows[row][col]).fontWeight(header && row == 0 ? .semibold : .regular)
                                    .frame(maxWidth: 350, alignment: .leading)
                            }
                        }
                        if row + 1 < rows.count { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }.monospacedDigit().font(.body).padding(10)
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        case .rule: Divider()
        }
    }
}
