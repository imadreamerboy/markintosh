import Foundation

enum Markdown {
    /// An HTML or fenced block can extend to EOF. Restore that boundary
    /// so the next file doesn't become part of a comment or code sample.
    static func terminatingFence(_ text: String) -> String {
        guard text.contains("```") || text.contains("~~~") || text.contains("<") else { return "" }
        var htmlEnd: String?
        var marker: UInt8 = 0, length = 0
        var listIndent = 0
        var rest = text.utf8[...]
        while !rest.isEmpty {
            let line = rest.prefix { $0 != 10 && $0 != 13 }
            rest = rest[line.endIndex...].dropFirst()
            if line.endIndex < text.utf8.endIndex, text.utf8[line.endIndex] == 13, rest.first == 10 {
                rest = rest.dropFirst()
            }
            if let end = htmlEnd {
                if end.isEmpty ? line.allSatisfy({ $0 == 32 || $0 == 9 })
                    : String(decoding: line, as: UTF8.self).localizedCaseInsensitiveContains(end) {
                    htmlEnd = nil
                }
                continue
            }
            let indent = line.prefix { $0 == 32 }.count
            if listIndent > 0, indent < listIndent {
                if line.allSatisfy({ $0 == 32 || $0 == 9 }) { continue }
                listIndent = 0
                length = 0
            }
            guard indent - listIndent < 4 else { continue }
            var value = line.dropFirst(indent)
            // A fence opened on the same line as a list marker belongs to
            // that list. Its indented end isn't a second top-level opener.
            if length == 0 {
                let digits = value.prefix(10).prefix { (48...57).contains($0) }.count
                let tail = value.dropFirst(digits)
                if digits < 10, let marker = tail.first,
                   digits == 0 ? [42, 43, 45].contains(marker) : [41, 46].contains(marker) {
                    let spaces = tail.dropFirst().prefix(5).prefix { $0 == 32 }.count
                    if (1...4).contains(spaces) {
                        let inside = tail.dropFirst(spaces + 1)
                        if let first = inside.first, (first == 96 || first == 126),
                           inside.prefix(3).count == 3, inside.prefix(3).allSatisfy({ $0 == first }) {
                            listIndent = indent + digits + 1 + spaces
                            value = inside
                        }
                    }
                }
            }
            if length == 0, value.first == 60 {
                let source = String(decoding: value, as: UTF8.self).lowercased()
                if let end = blockEnd(source) {
                    if end.isEmpty || !source.contains(end) { htmlEnd = end }
                    continue
                }
            }
            guard let first = value.first, first == 96 || first == 126 else { continue }
            let count = value.prefix { $0 == first }.count
            guard count >= 3 else { continue }
            let info = value.dropFirst(count)
            if length > 0 {
                if first == marker, count >= length, info.allSatisfy({ $0 == 32 || $0 == 9 }) {
                    length = 0
                    listIndent = 0
                }
            } else if first == 126 || !info.contains(first) {
                marker = first
                length = count
            }
        }
        let newline = text.last?.isNewline == true ? "" : "\n"
        if let htmlEnd, !htmlEnd.isEmpty { return newline + htmlEnd }
        guard length > 0, listIndent == 0 else { return "" }
        return newline + String(repeating: marker == 96 ? "`" : "~", count: length)
    }

    private static func blockEnd(_ line: String) -> String? {
        if line.hasPrefix("<!--") { return "-->" }
        if line.hasPrefix("<?") { return "?>" }
        if line.hasPrefix("<![cdata[") { return "]]>" }
        if line.hasPrefix("<!") { return ">" }
        let tag = line.dropFirst().prefix(while: \.isLetter)
        if ["pre", "script", "style", "textarea"].contains(String(tag)),
           line.dropFirst(tag.count + 1).first.map({ $0.isWhitespace || $0 == ">" }) ?? true {
            return "</\(tag)>"
        }
        // Block elements such as div and table end at the next blank line.
        if ["div", "table", "blockquote", "ul", "ol", "body", "section", "details",
            "article", "aside", "figure", "form", "p", "span"].contains(String(tag)),
           line.dropFirst(tag.count + 1).first.map({ $0.isWhitespace || $0 == ">" }) ?? false { return "" }
        return nil
    }

    static func escapeEntities(_ text: String) -> String {
        guard text.contains("&"), text.contains(";") else { return text }
        return text.replacingOccurrences(of: #"&(?=(?:[a-zA-Z][a-zA-Z0-9]{1,31}|#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6});)"#,
                                         with: "&amp;", options: .regularExpression)
    }

    /// Preserve literal tags and image syntax after the XML parser has
    /// decoded the source. Add the converter's own formatting separately.
    static func literal(_ text: String) -> String {
        escapeEntities(text).replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "[", with: "&#91;")
            .replacingOccurrences(of: "`", with: "&#96;")
    }

    private static func literalCell(_ text: String) -> String {
        var result = ""
        for character in escapeEntities(text) {
            switch character {
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "*", "_", "[", "]", "`", "~": result += "\\" + String(character)
            default: result.append(character)
            }
        }
        return result
    }

    /// Validate the rectangular result as soon as its minimum width is
    /// known. A sparse source with one wide row can otherwise expand a lot.
    static func checkTable(columns: Int, rows: Int) throws {
        guard (0...512).contains(columns) else { throw Limits.tooLarge }
        if columns > 0, rows > 250_000 / columns {
            throw ConversionError("This table would require more than 250,000 cells. Try a smaller section.")
        }
    }

    static func table(_ rows: [[String]], literal: Bool = false) throws -> String {
        var width = 0
        for row in rows where row.count > width {
            width = row.count
            try checkTable(columns: width, rows: rows.count)
        }
        guard width > 0 else { return "" }
        guard rows.contains(where: { row in row.contains { !$0.trimmed.isEmpty } }) else { return "" }
        // Keep short tables readable in a plain text editor. Avoid filling
        // large sheets and long narrative columns with whitespace.
        var widths = [Int](repeating: 3, count: width)
        if width <= 12 {
            for row in rows {
                for (column, field) in row.enumerated() {
                    widths[column] = max(widths[column], field.utf8.count)
                }
            }
        }
        let padded = width <= 12 && widths.reduce(1, +) + 3 * width <= 86
        var result = ""
        for (index, row) in rows.enumerated() {
            try Task.checkCancellation()
            if index > 0 { result += "\n" }
            result += "|"
            for column in 0..<width {
                let text = column < row.count ? row[column] : ""
                let safe = text.trimmed.replacingOccurrences(of: "\\", with: "\\\\")
                let value = (literal ? literalCell(safe) : safe).replacingOccurrences(of: "|", with: "\\|")
                    .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    .joined(separator: "<br>")
                let pad = padded ? String(repeating: " ", count: max(0, widths[column] - value.count)) : ""
                result += " \(value)\(pad) |"
            }
            if index == 0 {
                result += "\n|" + widths.map { " " + String(repeating: "-", count: padded ? $0 : 3) + " |" }.joined()
            }
            guard result.utf8.count <= Limits.output else { throw Limits.tooLarge }
        }
        return result
    }

    static func link(_ label: String, _ target: String?) -> String {
        guard let target, !target.contains(where: { $0.isNewline }),
              let link = URL(string: target), let scheme = link.scheme?.lowercased(),
              ["https", "http", "mailto"].contains(scheme) else { return label }
        let display = (label.isEmpty ? literal(target) : label)
            .replacingOccurrences(of: "\\", with: "&#92;")
            .replacingOccurrences(of: "[", with: "&#91;")
            .replacingOccurrences(of: "]", with: "&#93;")
        let url = link.absoluteString.replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
        return "[\(display)](\(url))"
    }

    static func code(_ text: String, language: String = "") -> String {
        let longest = text.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: max(3, longest + 1))
        let tag = language.filter { $0.isLetter || $0.isNumber || "-_+#".contains($0) }
        return "\(fence)\(tag)\n\(text)\(text.hasSuffix("\n") ? "" : "\n")\(fence)"
    }
}

struct Blocks {
    private(set) var text = ""
    mutating func add(_ value: String, separator: String = "\n\n") throws {
        if value.isEmpty { return }
        guard text.utf8.count + value.utf8.count + separator.utf8.count <= Limits.output else {
            throw Limits.tooLarge
        }
        if !text.isEmpty { text += separator }
        text += value
    }
}
