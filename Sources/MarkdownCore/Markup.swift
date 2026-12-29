import Foundation

enum Markup {
    /// Parse in memory only. Do not fetch a DTD or expand document-defined entities.
    static func parse(_ data: Data, html: Bool = false) throws -> XMLElement {
        guard data.count <= Limits.output else { throw Limits.tooLarge }
        let text = try TextReader.decode(data)
        guard text.range(of: "<!ENTITY", options: .caseInsensitive) == nil,
              html || text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil else {
            throw ConversionError("This document contains unsupported XML declarations.")
        }
        var options: XMLNode.Options = [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace]
        if html { options.insert(.documentTidyHTML) }
        // The HTML data initialiser can discard non-ASCII characters, even
        // numeric entities. Give the parser an already decoded string.
        let source = html ? WebPage.protectCodeSpaces(text) : text
        let document = try XMLDocument(xmlString: source, options: options)
        guard let root = document.rootElement() else { throw ConversionError("The document has no content.") }
        var count = 0
        func check(_ node: XMLElement, depth: Int) throws {
            count += 1
            guard count <= 300_000, depth < 96 else { throw Limits.tooLarge }
            if count.isMultiple(of: 512) { try Task.checkCancellation() }
            for child in node.elements { try check(child, depth: depth + 1) }
        }
        try check(root, depth: 0)
        root.detach()
        return root
    }
}

extension XMLElement {
    var tag: String { localName ?? "" }
    var value: String { stringValue ?? "" }
    var elements: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }

    func attr(_ key: String) -> String? {
        attribute(forName: key)?.stringValue
            ?? attributes?.first(where: { $0.localName == key })?.stringValue
    }

    /// Presentation slides also have a numeric, unqualified id. Only
    /// the relationship attribute refers to another part in the archive.
    var relationshipID: String? {
        attributes?.first {
            $0.localName == "id" &&
            ($0.uri == "http://schemas.openxmlformats.org/officeDocument/2006/relationships" ||
             $0.uri == "http://purl.oclc.org/ooxml/officeDocument/relationships")
        }?.stringValue
    }

    func child(_ tag: String) -> XMLElement? { elements.first { $0.tag == tag } }
    func children(_ tag: String) -> [XMLElement] { elements.filter { $0.tag == tag } }

    func descendants(_ tag: String) -> [XMLElement] {
        var result: [XMLElement] = []
        func visit(_ node: XMLElement) {
            for element in node.elements {
                if element.tag == tag { result.append(element) } else { visit(element) }
            }
        }
        visit(self)
        return result
    }
}

enum WebPage {
    /// Foundation's HTML tidy pass collapses whitespace in plain code spans
    /// before the tree is available. Preserve it as non-breaking spaces.
    static func protectCodeSpaces(_ text: String) -> String {
        guard text.localizedCaseInsensitiveContains("<code") else { return text }
        return text.replacing(/(?i)(<code(?:\s[^<>]*)?>)([^<>]*)(?=<\/code\s*>)/) { span in
            span.1 + span.2.replacingOccurrences(of: " ", with: "\u{a0}")
        }
    }

    static func markdown(_ data: Data) throws -> String {
        let root = try Markup.parse(data, html: true)
        let content = root.descendants("body").first ?? root
        return try render(content).trimmed
    }

    /// Markdown has no merged cells. Write their content once and keep
    /// every covered position empty, including positions in later rows.
    private static func table(_ node: XMLElement) throws -> String {
        let rows = node.descendants("tr")
        var result: [[String]] = []
        var occupied: [Int: Int] = [:]
        var width = 0
        var groupEnd = 0
        for (index, row) in rows.enumerated() {
            try Task.checkCancellation()
            if groupEnd == index {
                groupEnd += 1
                while groupEnd < rows.count, rows[groupEnd].parent === row.parent { groupEnd += 1 }
            }
            occupied = occupied.filter { $0.value > index }
            var values: [String] = []
            for cell in row.elements where cell.tag == "th" || cell.tag == "td" {
                while occupied[values.count] != nil { values.append("") }
                guard let across = Int(cell.attr("colspan") ?? "1"), (1...512).contains(across),
                      let down = Int(cell.attr("rowspan") ?? "1"), down >= 0,
                      values.count <= 512 - across else { throw Limits.tooLarge }
                let end = down == 0 ? groupEnd : index + min(down, groupEnd - index)
                for column in values.count..<(values.count + across) {
                    guard occupied[column] == nil else { throw ConversionError("Overlapping HTML table cells.") }
                    if end > index + 1 { occupied[column] = end }
                }
                width = max(width, values.count + across)
                guard index + 1 <= 250_000 / width else { throw Limits.tooLarge }
                values.append(try render(cell).trimmed)
                values.append(contentsOf: repeatElement("", count: across - 1))
            }
            if width > 0, index + 1 > 250_000 / width { throw Limits.tooLarge }
            result.append(values)
        }
        return try Markdown.table(result)
    }

    private static func render(_ node: XMLElement, indent: Int = 0) throws -> String {
        let tag = node.tag.lowercased()
        switch tag {
        case "script", "style", "head", "template", "noscript", "svg", "iframe", "object": return ""
        case "br": return "  \n"
        case "hr": return "\n\n---\n\n"
        case "img": return Markdown.literal(node.attr("alt") ?? "")
        case "pre": return "\n\n" + Markdown.code(node.value.replacingOccurrences(of: "\u{a0}", with: " ")) + "\n\n"
        case "code":
            let value = node.value.replacingOccurrences(of: "\u{a0}", with: " ")
                .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
            guard !value.isEmpty else { return "" }
            let ticks = value.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            let delimiter = String(repeating: "`", count: ticks + 1)
            let padded = value.hasPrefix(" ") && value.hasSuffix(" ") && value.contains(where: { $0 != " " })
            let space = ticks > 0 || padded ? " " : ""
            return delimiter + space + value + space + delimiter
        case "ol", "ul":
            var list: [String] = []
            let start = Int(node.attr("start") ?? "") ?? 1
            for (i, element) in node.children("li").enumerated() {
                let prefix = tag == "ol" ? "\(min(999_999, max(0, start)) + i). " : "- "
                let item = try render(element, indent: indent + prefix.count).trimmed
                list.append(String(repeating: " ", count: indent) + prefix + item)
            }
            return (indent == 0 ? "\n\n" : "\n") + list.joined(separator: "\n") + "\n\n"
        case "table":
            return "\n\n" + (try table(node)) + "\n\n"
        default: break
        }
        var text = ""
        for child in node.children ?? [] {
            if let element = child as? XMLElement {
                let value = try render(element, indent: indent)
                if value.hasPrefix("\n\n") && (text.isEmpty || text.hasSuffix("\n\n")) {
                    text += value.dropFirst(2)
                } else if value.first == " " && (text.last == " " || text.last == "\n") {
                    text += value.dropFirst()
                } else {
                    text += value
                }
            } else if child.kind == .text, let value = child.stringValue, !value.isEmpty {
                if text.last?.isWhitespace != true && value.first?.isWhitespace == true { text += " " }
                text += Markdown.literal(value.singleLine)
                if value.last?.isWhitespace == true && !text.hasSuffix("\n") && !text.hasSuffix(" ") {
                    text += " "
                }
            }
            guard text.utf8.count <= Limits.output else { throw Limits.tooLarge }
        }
        let content = text.trimmed
        guard !content.isEmpty else { return text.isEmpty ? "" : " " }
        let leading = text.first == " " ? " " : ""
        let trailing = text.last == " " ? " " : ""
        switch tag {
        case "a": return leading + Markdown.link(content, node.attr("href")) + trailing
        case "b", "strong": return leading + "**\(content)**" + trailing
        case "i", "em": return leading + "*\(content)*" + trailing
        case "h1", "h2", "h3", "h4", "h5", "h6":
            return "\n\n" + String(repeating: "#", count: Int(tag.suffix(1)) ?? 1) + " \(content)\n\n"
        case "blockquote": return "\n\n> " + content.replacingOccurrences(of: "\n", with: "\n> ") + "\n\n"
        case "p", "article", "div", "section", "main", "address": return "\n\n\(content)\n\n"
        default: return text
        }
    }
}
