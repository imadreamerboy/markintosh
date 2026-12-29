import AppKit

enum TextReader {
    static func read(_ url: URL, input: Input) throws -> Document {
        let data = try Data(contentsOf: url)
        guard data.count <= Limits.output else { throw Limits.tooLarge }
        let text: String
        switch input.format {
        case "rtf":
            guard let richText = NSAttributedString(rtf: data, documentAttributes: nil) else {
                throw ConversionError("Couldn’t open this RTF document.")
            }
            text = richText.string
        case "ipynb": text = try notebook(data)
        case "html", "htm": text = try WebPage.markdown(data)
        case "csv", "tsv":
            text = try Markdown.table(Delimited.rows(decode(data), separator: input.format == "tsv" ? "\t" : ","), literal: true)
        default: text = try decode(data)
        }
        let notices = input.format == "rtf" ? ["RTF formatting is omitted."] : []
        return Document(source: input, markdown: text, notices: notices)
    }

    static func decode(_ data: Data) throws -> String {
        let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        let content = data.starts(with: [0xef, 0xbb, 0xbf]) ? data.dropFirst(3) : data[...]
        guard let value = String(data: content, encoding: utf16 ? .utf16 : .utf8), !value.contains("\0") else {
            throw ConversionError("Save the file as UTF-8 or UTF-16 text before converting it.")
        }
        return value
    }

    private static func notebook(_ data: Data) throws -> String {
        let invalid = ConversionError("This notebook has missing or unreadable cells.")
        guard let notebook = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cells = notebook["cells"] as? [[String: Any]] else { throw invalid }
        let metadata = notebook["metadata"] as? [String: Any]
        let language = (metadata?["language_info"] as? [String: Any])?["name"] as? String ?? ""
        func source(_ value: Any?) -> String? {
            (value as? [String])?.joined() ?? (value as? String)
        }
        var result = Blocks()
        for cell in cells {
            try Task.checkCancellation()
            guard let type = cell["cell_type"] as? String, let text = source(cell["source"]) else { throw invalid }
            if type == "code" {
                try result.add(Markdown.code(text, language: language))
                for output in cell["outputs"] as? [[String: Any]] ?? [] {
                    let content = output["data"] as? [String: Any]
                    if let plain = source(output["text"] ?? content?["text/plain"]) {
                        try result.add(Markdown.code(plain))
                    }
                }
            } else {
                try result.add(text)
            }
        }
        return result.text
    }
}

enum Delimited {
    /// Quoted fields can contain separators, doubled quotes and line breaks.
    static func rows(_ text: String, separator: Character) throws -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var afterQuote = false
        var fields = 0
        var invalid: ConversionError { ConversionError("Check the quotation marks in row \(rows.count + 1) of the text file.") }
        func finishField() throws {
            fields += 1
            guard row.count < 512, fields <= 250_000 else { throw Limits.tooLarge }
            row.append(field)
            field = ""
            afterQuote = false
        }
        for character in text {
            if quoted {
                if character == "\"" {
                    quoted = false
                    afterQuote = true
                } else {
                    field.append(character)
                }
            } else if character == separator {
                try finishField()
            } else if character.isNewline {
                try Task.checkCancellation()
                try finishField()
                rows.append(row)
                row = []
            } else if character == "\"" && (field.isEmpty || afterQuote) {
                if afterQuote { field.append("\"") }
                quoted = true
                afterQuote = false
            } else if afterQuote {
                guard character.isWhitespace else { throw invalid }
            } else {
                field.append(character)
            }
        }
        guard !quoted else { throw invalid }
        if afterQuote || !field.isEmpty || !row.isEmpty {
            try finishField()
            rows.append(row)
        }
        return rows
    }
}
